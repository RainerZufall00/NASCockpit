import Foundation
import Synchronization
import Domain

/// URLSession-based transport for one NAS: ephemeral (own cookie storage, no cache),
/// HTTPS with the certificate decision by `PinningDelegate`; HTTP only for private hosts.
public final class PinnedTransport: HTTPTransport {
    private let delegate: PinningDelegate
    private let session: URLSession
    /// Files take longer than the 5 minutes an API call may take. Same delegate, so the same certificate rules.
    private let transferSession: URLSession
    /// A terminal may be silent for hours, which the other sessions would take for a dead connection.
    private let socketSession: URLSession

    public init(pinnedSPKI: String?, trustedName: String? = nil, requestTimeout: TimeInterval = 10) {
        delegate = PinningDelegate(pinnedSPKI: pinnedSPKI, trustedName: trustedName)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = false
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpAdditionalHeaders = ["User-Agent": "NASCockpit"]
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        transferSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        configuration.timeoutIntervalForRequest = 24 * 60 * 60
        socketSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
        transferSession.invalidateAndCancel()
        socketSession.invalidateAndCancel()
    }

    public func updatePin(spki: String?, trustedName: String?) {
        delegate.updatePin(spki: spki, trustedName: trustedName)
    }

    public func invalidate() {
        session.invalidateAndCancel()
        transferSession.invalidateAndCancel()
        socketSession.invalidateAndCancel()
    }

    public func send(_ request: URLRequest) async throws -> Data {
        let response = try await fetch(request)
        guard response.isSuccess else { throw TransportError.httpStatus(response.status) }
        return response.body
    }

    public func fetch(_ request: URLRequest) async throws -> HTTPResponse {
        try await checked(request) {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, let url = http.url else { throw TransportError.invalidResponse }
            let cookies = HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:], for: url)
            return HTTPResponse(status: http.statusCode, body: data, cookies: Dictionary(cookies.map { ($0.name, $0.value) }) { $1 })
        }
    }

    public func download(_ request: URLRequest, progress: @escaping ProgressHandler) async throws -> HTTPDownload {
        try await checked(request) {
            let observer = TransferObserver()
            let (file, response) = try await observer.reporting(progress, received: true) {
                try await transferSession.download(for: request, delegate: observer)
            }
            guard let http = response as? HTTPURLResponse else { throw TransportError.invalidResponse }
            let disposition = http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased() ?? ""
            return HTTPDownload(status: http.statusCode, file: file, isAttachment: disposition.hasPrefix("attachment"))
        }
    }

    public func upload(_ request: URLRequest, body: URL, progress: @escaping ProgressHandler) async throws -> HTTPResponse {
        try await checked(request) {
            let observer = TransferObserver()
            let (data, response) = try await observer.reporting(progress, received: false) {
                try await transferSession.upload(for: request, fromFile: body, delegate: observer)
            }
            guard let http = response as? HTTPURLResponse else { throw TransportError.invalidResponse }
            return HTTPResponse(status: http.statusCode, body: data)
        }
    }

    /// Same delegate, so the same certificate rules as for every other request.
    public func openSocket(_ request: URLRequest) throws -> any WebSocketConnection {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw TransportError.invalidRequest }
        components.scheme = "wss"
        var socketRequest = request
        socketRequest.url = components.url
        socketRequest.timeoutInterval = 24 * 60 * 60
        let task = socketSession.webSocketTask(with: socketRequest)
        task.resume()
        return PinnedSocket(task: task, request: request, transport: self)
    }

    /// Address check before and certificate errors after any request.
    fileprivate func checked<T: Sendable>(_ request: URLRequest, _ body: () async throws -> T) async throws -> T {
        guard let url = request.url, let scheme = url.scheme?.lowercased(), let host = url.host() else {
            throw TransportError.invalidRequest
        }
        // Defense in depth: plain HTTP never leaves the local network / VPN.
        guard scheme == "https" || (scheme == "http" && ServerAddress.isPrivateNetworkHost(host)) else {
            throw TransportError.invalidRequest
        }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        do {
            return try await body()
        } catch let error as TransportError {
            throw error
        } catch {
            switch delegate.observation(host: host, port: port) {
            case .untrusted(let info): throw TransportError.untrustedCertificate(info)
            case .mismatch(let info): throw TransportError.fingerprintMismatch(observed: info)
            case .unsupportedKey: throw TransportError.unreachable
            case .trusted, .none: throw Self.map(error)
            }
        }
    }

    static func map(_ error: any Error) -> TransportError {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .unreachable }
        switch urlError.code {
        case .timedOut: return .timeout
        case .cancelled: return .cancelled
        default: return .unreachable
        }
    }
}

private final class PinnedSocket: WebSocketConnection {
    private let task: URLSessionWebSocketTask
    private let request: URLRequest
    /// Kept alive: the session ends with it.
    private let transport: PinnedTransport

    init(task: URLSessionWebSocketTask, request: URLRequest, transport: PinnedTransport) {
        self.task = task
        self.request = request
        self.transport = transport
    }

    func send(_ data: Data) async throws {
        try await run { try await self.task.send(.data(data)) }
    }

    func receive() async throws -> Data {
        try await run {
            switch try await self.task.receive() {
            case .data(let data): data
            case .string(let text): Data(text.utf8)
            @unknown default: Data()
            }
        }
    }

    func close() {
        task.cancel(with: .normalClosure, reason: nil)
    }

    private func run<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        try await transport.checked(request) {
            do {
                return try await body()
            } catch {
                // The server answered, but not with a WebSocket.
                if let response = task.response as? HTTPURLResponse, response.statusCode >= 400 {
                    throw TransportError.httpStatus(response.statusCode)
                }
                throw error
            }
        }
    }
}

/// Reads the byte counts of one transfer a few times per second. The async `download(for:)` does not call
/// the progress methods of its delegate, but it does hand over the task.
private final class TransferObserver: NSObject, URLSessionTaskDelegate, Sendable {
    private let task = Mutex<URLSessionTask?>(nil)

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        self.task.withLock { $0 = task }
    }

    func reporting<T: Sendable>(_ progress: @escaping ProgressHandler, received: Bool, _ body: () async throws -> T) async throws -> T {
        let poll = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(300))
                guard let task = self.task.withLock({ $0 }) else { continue }
                let done = received ? task.countOfBytesReceived : task.countOfBytesSent
                let expected = received ? task.countOfBytesExpectedToReceive : task.countOfBytesExpectedToSend
                // A folder is zipped while it is sent, so its size is not known.
                progress(expected > 0 ? Double(done) / Double(expected) : nil)
            }
        }
        defer { poll.cancel() }
        return try await body()
    }
}
