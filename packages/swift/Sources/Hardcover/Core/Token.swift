import Foundation

/// A token the SDK refuses before sending anything (missing, a refresh token, an auth code).
public struct InvalidTokenError: Error, Sendable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

/// Cleans a pasted token (whitespace, "Bearer ") and refuses values that can
/// never be a bearer token. Rules and messages come from shared/auth.json.
func normalizeToken(_ raw: String?, warn: (String) -> Void) throws -> String {
    var token = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if let range = token.range(of: #"^bearer(\s+|$)"#, options: [.regularExpression, .caseInsensitive]) {
        token = String(token[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    guard !token.isEmpty else { throw InvalidTokenError(message: AuthConstants.missingMessage) }

    if let rule = AuthConstants.prefixes.first(where: { token.hasPrefix($0.prefix) }) {
        if rule.refuse { throw InvalidTokenError(message: rule.message) }
        warn(rule.message)
    }

    return token
}
