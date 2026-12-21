import Foundation
import Domain

struct DSMSession: Sendable, Equatable {
    let sid: String
    let synoToken: String?
}

/// Builds `https://<host>:<port>/webapi/<path>` requests (`http://` only for private hosts).
/// Reads are GET, writes POST (`application/x-www-form-urlencoded`).
enum DSMRequestBuilder {
    /// RFC 3986 unreserved characters. Everything else is percent-encoded, including `+`,
    /// which DSM would otherwise decode as a space.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func request(
        address: ServerAddress,
        path: String,
        params: [String: String],
        isWrite: Bool,
        timeout: TimeInterval,
        session: DSMSession?
    ) throws -> URLRequest {
        // HTTP only for hosts in the local network / VPN; a public host is refused instead of downgraded.
        guard address.usesHTTPS || address.allowsPlainHTTP else { throw DSMError.invalidAddress }
        let scheme = address.usesHTTPS ? "https" : "http"
        guard address.port > 0, address.port < 65536, !address.urlHost.isEmpty,
              let url = URL(string: "\(scheme)://\(address.urlHost):\(address.port)/webapi/\(path)")
        else { throw DSMError.invalidAddress }

        var all = params
        if let session { all["_sid"] = session.sid }
        let encoded = formEncode(all)

        var request: URLRequest
        if isWrite {
            request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(encoded.utf8)
        } else {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw DSMError.invalidAddress }
            components.percentEncodedQuery = encoded
            guard let queryURL = components.url else { throw DSMError.invalidAddress }
            request = URLRequest(url: queryURL)
            request.httpMethod = "GET"
        }
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = session?.synoToken {
            request.setValue(token, forHTTPHeaderField: "X-SYNO-TOKEN")
        }
        return request
    }

    /// `multipart/form-data` upload. The call itself goes into the query, the fields and the file into the body
    /// (see `writeMultipart`), which the transport streams from disk.
    static func upload(address: ServerAddress, path: String, params: [String: String], boundary: String, session: DSMSession?) throws -> URLRequest {
        // The timeout counts time without any traffic; DSM needs a moment to store a large file at the end.
        var request = try self.request(address: address, path: path, params: params, isWrite: false, timeout: 600, session: session)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// Writes the multipart body for one file. DSM wants the fields before the file.
    static func writeMultipart(fields: [(String, String)], file: URL, fileName: String, boundary: String, to destination: URL) throws {
        var head = ""
        for (name, value) in fields {
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }
        // Quotes and line breaks would end the header early; browsers escape them the same way.
        let safeName = fileName
            .replacing("\"", with: "%22")
            .replacing("\r", with: "%0D")
            .replacing("\n", with: "%0A")
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n"
        head += "Content-Type: application/octet-stream\r\n\r\n"

        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        try Data(head.utf8).write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try output.seekToEnd()
        while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: chunk)
        }
        try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    static func formEncode(_ params: [String: String]) -> String {
        params
            .sorted { $0.key < $1.key }
            .map { "\(escape($0.key))=\(escape($0.value))" }
            .joined(separator: "&")
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Parses parameters back out of a request (used by tests and mock transports).
    static func parameters(of request: URLRequest) -> [String: String] {
        let query: String?
        if request.httpMethod == "POST", let body = request.httpBody {
            query = String(decoding: body, as: UTF8.self)
        } else {
            query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.percentEncodedQuery }
        }
        var result: [String: String] = [:]
        for pair in (query ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let key = parts.first?.removingPercentEncoding else { continue }
            result[key] = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        }
        return result
    }
}
