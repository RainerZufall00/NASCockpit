import Foundation
import Domain

public enum TransportError: Error, Sendable, Hashable {
    /// No pin yet and the system does not trust the certificate → ask the user (TOFU).
    case untrustedCertificate(CertificateInfo)
    /// A pin exists and the server presented a different public key.
    case fingerprintMismatch(observed: CertificateInfo)
    case timeout
    case unreachable
    case cancelled
    case invalidRequest
    case invalidResponse
    case httpStatus(Int)
}

/// Status code and body of any HTTP response, including error responses.
public struct HTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    /// Cookies the response sets, by name. Proxmox Backup Server can hand out its ticket this way.
    public let cookies: [String: String]

    public init(status: Int, body: Data, cookies: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.cookies = cookies
    }

    public var isSuccess: Bool { (200..<300).contains(status) }
}

/// A response whose body was written to a file.
public struct HTTPDownload: Sendable {
    public let status: Int
    /// Temporary file; the receiver moves or deletes it.
    public let file: URL
    /// The server sent the body as a file (`Content-Disposition: attachment`), not as an API answer.
    public let isAttachment: Bool

    public init(status: Int, file: URL, isAttachment: Bool) {
        self.status = status
        self.file = file
        self.isAttachment = isAttachment
    }
}

/// An open WebSocket. Errors are `TransportError`.
public protocol WebSocketConnection: Sendable {
    func send(_ data: Data) async throws
    func receive() async throws -> Data
    func close()
}

/// Sends HTTPS requests for exactly one server. Abstracted so the connection logic
/// can be tested without a network.
public protocol HTTPTransport: Sendable {
    /// Returns the body of a 2xx response or throws `TransportError`.
    func send(_ request: URLRequest) async throws -> Data
    /// Returns status and body of any HTTP response; throws `TransportError` only when no response arrived.
    /// Backends whose error details live in the body of a 4xx/5xx response (Proxmox) use this.
    func fetch(_ request: URLRequest) async throws -> HTTPResponse
    /// Writes the body of the response to a temporary file, for files of any size.
    func download(_ request: URLRequest, progress: @escaping ProgressHandler) async throws -> HTTPDownload
    /// Sends the file as the request body without loading it into memory.
    func upload(_ request: URLRequest, body: URL, progress: @escaping ProgressHandler) async throws -> HTTPResponse
    /// Connects in the background: a failure shows up in the first `send` or `receive`.
    func openSocket(_ request: URLRequest) throws -> any WebSocketConnection
    /// The key the user trusted and, for a publicly trusted certificate, its name (see `PinningDelegate`).
    func updatePin(spki: String?, trustedName: String?)
    func invalidate()
}

extension HTTPTransport {
    public func fetch(_ request: URLRequest) async throws -> HTTPResponse {
        HTTPResponse(status: 200, body: try await send(request))
    }

    public func download(_ request: URLRequest, progress: @escaping ProgressHandler) async throws -> HTTPDownload {
        throw TransportError.invalidRequest
    }

    public func upload(_ request: URLRequest, body: URL, progress: @escaping ProgressHandler) async throws -> HTTPResponse {
        throw TransportError.invalidRequest
    }

    public func openSocket(_ request: URLRequest) throws -> any WebSocketConnection {
        throw TransportError.invalidRequest
    }
}
