import Foundation
import Testing
@testable import Hardcover

// Runs shared/conformance/cases.json against the client with a mock
// transport and a fake clock. Read straight from disk: nothing is copied.
let sharedDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared")

private func loadCases() -> [JSONValue] {
    let data = try! Data(contentsOf: sharedDir.appendingPathComponent("conformance/cases.json"))
    return try! JSONDecoder().decode(JSONValue.self, from: data).arrayValue!
}

private let cases = loadCases()

/// Serves canned responses in order and counts requests.
final class MockTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [JSONValue]
    private(set) var requests = 0

    init(_ responses: [JSONValue]) { queue = responses }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let next: JSONValue? = lock.withLock {
            requests += 1
            return queue.isEmpty ? nil : queue.removeFirst()
        }
        guard let next else { throw TransportFailure(.network, "mock: no response left") }
        if next["network"] != nil { throw TransportFailure(.network, "mock: \(next["network"]!.stringValue ?? "drop")") }

        var headers: [String: String] = [:]
        for (k, v) in next["headers"]?.objectValue ?? [:] { headers[k] = v.stringValue }
        let body = try JSONEncoder().encode(next["body"] ?? .null)
        return HTTPResponse(status: Int((try? next["status"]?.decode(Double.self)) ?? 0), headers: headers, body: body)
    }
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var slept: [Double] = []
    func sleep(_ d: Duration) {
        let (s, atto) = d.components
        lock.withLock { slept.append(Double(s) + Double(atto) / 1e18) }
    }
}

/// An error's fields (its own and inherited) as JSON, for comparing with `expect.fields`.
private func reflect(_ value: Any) -> JSONValue {
    switch value {
    case let v as String: return .string(v)
    case let v as Bool: return .bool(v)
    case let v as Int: return .number(Double(v))
    case let v as Double: return .number(v)
    case let v as JSONValue: return v
    case let v as any RawRepresentable: return reflect(v.rawValue)
    case let v as [Any]: return .array(v.map(reflect))
    default: break
    }
    let mirror = Mirror(reflecting: value)
    if mirror.displayStyle == .optional { return mirror.children.first.map { reflect($0.value) } ?? .null }
    var object: [String: JSONValue] = [:]
    var current: Mirror? = mirror
    while let m = current {
        for child in m.children { if let label = child.label { object[label] = reflect(child.value) } }
        current = m.superclassMirror
    }
    return .object(object)
}

/// Does `value` hold everything in `wanted`? Extra keys are fine.
private func contains(_ value: JSONValue?, _ wanted: JSONValue) -> Bool {
    guard let fields = wanted.objectValue else { return value == wanted }
    return fields.allSatisfy { contains(value?[$0.key], $0.value) }
}

/// "errors[0].code" → value.
private func lookup(_ root: JSONValue, _ path: String) -> JSONValue? {
    var value: JSONValue? = root
    for part in path.split(separator: ".") {
        var key = String(part)
        var index: Int?
        if let open = key.firstIndex(of: "[") {
            index = Int(key[key.index(after: open)..<key.index(before: key.endIndex)])
            key = String(key[..<open])
        }
        value = value?[key]
        if let index { value = value?[index] }
    }
    return value
}

@Test("cases.json", arguments: cases.map { $0["id"]!.stringValue! })
func conformanceCase(_ id: String) async throws {
    let spec = cases.first { $0["id"]?.stringValue == id }!
    if let pending = spec["pending"]?.arrayValue, pending.contains("swift") { return }

    let transport = MockTransport(spec["responses"]?.arrayValue ?? [])
    let clock = FakeClock()
    var options = HardcoverClient.Options()
    options.transport = transport
    options.sleep = { clock.sleep($0) }
    options.onWarning = { _ in }
    if let random = try spec["random"]?.decode(Double.self) { options.random = { random } }
    if let retries = spec["client"]?["maxRetries"] { options.maxRetries = Int(try retries.decode(Double.self)) }
    let client = try HardcoverClient(token: "hc_pat_test", options: options)

    let calls = spec["calls"]?.arrayValue ?? [spec["call"]!]
    var outcome: Result<JSONValue, any Error> = .success(.null)
    for call in calls {
        let variables = call["variables"]?.objectValue ?? [:]
        outcome = await Result {
            if call["op"]?.stringValue == "raw" {
                return try await client.graphql(call["query"]!.stringValue!, variables: variables)
            }
            let name = call["op"]!.stringValue!
            let op = try #require(Operations.all[name], "No shared operation named \(name)")
            return try await client.request(op, variables: variables)
        }
    }

    let expect = spec["expect"]!
    if let requests = expect["requests"] { #expect(transport.requests == Int(try requests.decode(Double.self)), "requests") }
    if let slept = expect["sleptSeconds"]?.arrayValue {
        #expect(clock.slept == slept.compactMap { try? $0.decode(Double.self) }, "sleptSeconds")
    }
    if let wanted = expect["rateLimit"] {
        let state = try #require(await client.rateLimit)
        #expect(contains(reflect(state), wanted), "rateLimit")
    }

    if expect["result"]?.stringValue == "ok" {
        if case .failure(let error) = outcome { Issue.record("expected ok, got \(error)") }
        return
    }

    let wanted = expect["result"]!
    guard case .failure(let error) = outcome else {
        Issue.record("expected \(wanted["error"]?.stringValue ?? "?"), got ok")
        return
    }
    let hardcoverError = try #require(error as? HardcoverError, "not a HardcoverError: \(error)")
    #expect(hardcoverErrorName(hardcoverError) == wanted["error"]?.stringValue)

    let fields = reflect(hardcoverError)
    for (path, value) in wanted["fields"]?.objectValue ?? [:] {
        #expect(lookup(fields, path) == value, "field \(path)")
    }
}
