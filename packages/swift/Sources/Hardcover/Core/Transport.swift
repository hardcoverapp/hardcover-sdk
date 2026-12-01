import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Sendable {
    public var url: URL
    public var headers: [String: String]
    public var body: Data
}

public struct HTTPResponse: Sendable {
    public var status: Int
    /// Header names are lowercased.
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { $1 })
        self.body = body
    }
}

/// The HTTP seam: URLSessionTransport in apps, a mock in tests.
public protocol Transport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// The request never produced a response. `kind` decides which HardcoverError it becomes.
public struct TransportFailure: Error, Sendable {
    public enum Kind: Sendable { case network, timeout }
    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

public struct URLSessionTransport: Transport {
    let session: URLSession
    let timeout: TimeInterval

    public init(session: URLSession = .shared, timeoutMs: Int = ClientConstants.timeoutMs) {
        self.session = session
        self.timeout = TimeInterval(timeoutMs) / 1000
    }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw TransportFailure(.network, "Not an HTTP response") }
            var headers: [String: String] = [:]
            for (key, value) in http.allHeaderFields {
                if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
            }
            return HTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as URLError where error.code == .timedOut {
            throw TransportFailure(.timeout, error.localizedDescription)
        } catch let failure as TransportFailure {
            throw failure
        } catch {
            throw TransportFailure(.network, error.localizedDescription)
        }
    }
}
