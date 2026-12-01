import Foundation

/// One entry of a GraphQL `errors` array.
public struct GraphQLErrorDetail: Sendable, Hashable {
    public let message: String
    public let path: String?
    public let code: String?
}

/// A shared operation: its name, kind and full document text.
public struct Operation: Sendable, Hashable {
    public enum Kind: String, Sendable { case query, mutation, subscription }
    public let name: String
    public let kind: Kind
    public let document: String
}

/// A shared operation paired with its generated response type.
public struct TypedOperation<Result: Decodable & Sendable>: Sendable {
    public let operation: Operation
    public init(_ operation: Operation) { self.operation = operation }
}

/// Turns HTTP responses into data or one of the shared errors (shared/errors.json).
enum Responses {
    static func parse(_ body: Data) -> JSONValue? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: body) else { return nil }
        if case .object = value { return value }
        if case .array = value { return value }
        return nil
    }

    /// Maps a non-2xx response onto the taxonomy. Nil for a 2xx.
    static func classify(_ response: HTTPResponse, _ payload: JSONValue?, rateLimit: RateLimitState?, operationName: String?) -> HardcoverError? {
        let status = response.status
        if (200..<300).contains(status) { return nil }

        // The gateway, Hasura and Rails each put the message somewhere different.
        let code = payload?["error"]?.stringValue
        let firstError = payload?["errors"]?[0]?.stringValue
        let message = payload?["error_description"]?.stringValue ?? payload?["message"]?.stringValue ?? code ?? firstError ?? "HTTP \(status)"

        switch status {
        case 401:
            return AuthenticationError(message, status: status, operationName: operationName)
        case 403:
            if code == "insufficient_scope" {
                let scopes = (payload?["scope"]?.stringValue ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
                return ScopeError(message, missingScopes: scopes, status: status, operationName: operationName)
            }
            if code == "unsupported_operation" { return UnsupportedOperationError(message, status: status, operationName: operationName) }
            if code == "top_level_limit_exceeded" || firstError == "request_exceeds_capacity" {
                return RequestTooLargeError(message, status: status, operationName: operationName)
            }
            return HardcoverError(message, status: status, operationName: operationName)
        case 400:
            return InvalidRequestError(message, status: status, operationName: operationName)
        case 408:
            return TimeoutError(message, mayHaveSucceeded: false, status: status, operationName: operationName)
        case 429:
            return rateLimitError(response, message, rateLimit, operationName: operationName)
        case 500...:
            return ServerError(message, status: status, operationName: operationName)
        default:
            return HardcoverError(message, status: status, operationName: operationName)
        }
    }

    // Which window ran out decides how long to wait: the daily cap or the burst.
    private static func rateLimitError(_ response: HTTPResponse, _ message: String, _ rateLimit: RateLimitState?, operationName: String?) -> RateLimitError {
        let dailySpent = rateLimit?.daily?.remaining == 0
        let limit = dailySpent ? rateLimit?.daily?.limit : rateLimit?.burst?.limit
        let remaining = dailySpent ? rateLimit?.daily?.remaining : rateLimit?.burst?.remaining
        let reset = dailySpent ? rateLimit?.daily?.resetSeconds : rateLimit?.burst?.resetSeconds

        // Prefer the server's Retry-After; fall back to the bucket's reset time.
        let retryAfter = response.headers["retry-after"].flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }

        return RateLimitError(
            message,
            retryAfterSeconds: retryAfter ?? Double(reset ?? 1),
            window: dailySpent ? .daily : .burst,
            limit: limit,
            remaining: remaining,
            status: response.status,
            operationName: operationName
        )
    }

    /// A 2xx body to its data, or the GraphQL or action error it reported.
    static func toData(_ payload: JSONValue?, status: Int, operationName: String?) throws -> JSONValue {
        guard let payload else { throw HardcoverError("Response was not valid JSON", status: status, operationName: operationName) }

        if let errors = payload["errors"]?.arrayValue, !errors.isEmpty {
            let details = errors.map {
                GraphQLErrorDetail(
                    message: $0["message"]?.stringValue ?? "Unknown GraphQL error",
                    path: $0["extensions"]?["path"]?.stringValue,
                    code: $0["extensions"]?["code"]?.stringValue
                )
            }
            let data = payload["data"].flatMap { $0 == .null ? nil : $0 }
            throw GraphQLError(details.first?.message ?? "GraphQL error", errors: details, data: data, status: status, operationName: operationName)
        }

        let data = payload["data"] ?? .object([:])
        try assertNoActionErrors(data, operationName: operationName)
        return data
    }

    // Hasura actions report failures inside `data` with HTTP 200, as either
    // `error: String` or `errors: [String]`.
    private static func assertNoActionErrors(_ data: JSONValue, operationName: String?) throws {
        guard let fields = data.objectValue else { return }
        for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
            guard let envelope = value.objectValue else { continue }
            var messages: [String] = []
            if let error = envelope["error"]?.stringValue, !error.isEmpty { messages.append(error) }
            if let errors = envelope["errors"]?.arrayValue {
                messages += errors.map { $0.stringValue ?? String(describing: $0) }
            }
            if !messages.isEmpty {
                throw ActionError(messages.joined(separator: "; "), operation: field, messages: messages, data: data, operationName: operationName)
            }
        }
    }
}
