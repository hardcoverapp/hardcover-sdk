import Foundation
import Testing
@testable import Hardcover

// Runs shared/conformance/vectors.json: pure functions, one input, one output.
private let vectors: JSONValue = {
    let data = try! Data(contentsOf: sharedDir.appendingPathComponent("conformance/vectors.json"))
    return try! JSONDecoder().decode(JSONValue.self, from: data)
}()

struct Vector: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let input: JSONValue
    let output: JSONValue
}

private func cases(_ group: String) -> [Vector] {
    vectors[group]!["cases"]!.arrayValue!.map {
        Vector(testDescription: $0["name"]!.stringValue!, input: $0["in"] ?? .null, output: $0["out"] ?? .null)
    }
}

@Test("rateLimit", arguments: cases("rateLimit"))
func rateLimitVector(_ vector: Vector) throws {
    let headers = try vector.input["headers"]!.decode([String: String].self)
    let now = try vector.input["now"]?.decode(Double.self) ?? 0

    let state = RateLimitHeaders.parse(headers, now: Date(timeIntervalSince1970: now))
    #expect(state == (vector.output == .null ? nil : try vector.output.decode(RateLimitState.self)))
}

@Test("requestCost", arguments: cases("requestCost"))
func requestCostVector(_ vector: Vector) throws {
    #expect(RequestCost.of(vector.input.stringValue!) == Int(try vector.output.decode(Double.self)))
}

@Test("token", arguments: cases("token"))
func tokenVector(_ vector: Vector) throws {
    var warnings: [String] = []
    let result = Result { try normalizeToken(vector.input.stringValue) { warnings.append($0) } }

    switch vector.output["error"]?.stringValue {
    case nil:
        #expect(try result.get() == vector.output["token"]?.stringValue)
        let rule = AuthConstants.prefixes.first { $0.prefix == vector.output["warning"]?.stringValue }
        #expect(warnings == [rule?.message].compactMap { $0 })

    case "missingToken":
        let error = #expect(throws: InvalidTokenError.self) { try result.get() }
        #expect(error?.message == AuthConstants.missingMessage)

    default:
        let error = #expect(throws: InvalidTokenError.self) { try result.get() }
        let rule = AuthConstants.prefixes.first { $0.prefix == vector.output["prefix"]?.stringValue }
        #expect(error?.message == rule?.message)
    }
}

@Test("isbn", arguments: cases("isbn"))
func isbnVector(_ vector: Vector) {
    #expect(cleanISBN(vector.input.stringValue!) == vector.output.stringValue)
}

@Test("localDate", arguments: cases("localDate"))
func localDateVector(_ vector: Vector) throws {
    let instant = try #require(try? Date(vector.input["instant"]!.stringValue!, strategy: .iso8601))
    let timeZone = try #require(TimeZone(identifier: vector.input["timeZone"]!.stringValue!))
    #expect(localDate(instant, in: timeZone) == vector.output.stringValue)
}

@Test func clientHeaderNamesTheSDKAndUserAgentIsTheApps() async throws {
    let transport = RecordingTransport()
    var options = HardcoverClient.Options()
    options.transport = transport
    options.userAgent = "my-app/1.0"

    _ = try await HardcoverClient(token: "hc_pat_test", options: options).request(Operations.me)

    let headers = try #require(transport.headers)
    #expect(headers["user-agent"] == "my-app/1.0")
    #expect(headers["X-Hardcover-Client"] == "hardcover-sdk-swift/\(HardcoverSDK.version)")
}

private final class RecordingTransport: Transport, @unchecked Sendable {
    private(set) var headers: [String: String]?

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        headers = request.headers
        return HTTPResponse(status: 200, body: Data(#"{"data":{"me":[]}}"#.utf8))
    }
}
