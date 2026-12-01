import Foundation
@testable import Hardcover

// What the conformance runners share: reading cases from disk, and answering
// requests the way the server would.

func loadJSON(_ path: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: sharedDir.appendingPathComponent(path)))
}

private let shapes: JSONValue = {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("shapes.json")
    return try! JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
}()

/// A shared case's response as the server would send it to this SDK: field names
/// aliased to camelCase, and the non-null fields the case left out filled in.
/// The cases list only the fields they're about.
func asServed(_ data: JSONValue, operation: String) -> JSONValue {
    guard let shape = shapes[operation]?.objectValue else { return data }
    return filled(data, shape)
}

private func filled(_ value: JSONValue, _ shape: [String: JSONValue]) -> JSONValue {
    if case .array(let items) = value { return .array(items.map { filled($0, shape) }) }
    guard case .object(let given) = value else { return value }

    var out: [String: JSONValue] = [:]
    for (key, field) in shape {
        let api = field["api"]?.stringValue ?? key

        if let present = given[api] ?? given[key] {
            out[key] = field["fields"]?.objectValue.map { filled(present, $0) } ?? present
        } else if field["nullable"] == .bool(true) {
            out[key] = .null
        } else if field["list"] == .bool(true) {
            out[key] = .array([])
        } else if let nested = field["fields"]?.objectValue {
            out[key] = filled(.object([:]), nested)
        } else {
            out[key] = field["zero"] ?? .null
        }
    }
    return .object(out)
}

func camelCased(_ name: String) -> String {
    let parts = name.split(separator: "_").map(String.init)
    return parts.dropFirst().reduce(parts.first ?? "") { $0 + $1.prefix(1).uppercased() + $1.dropFirst() }
}

/// Does `value` hold everything in `wanted` (written with API names)? Lists match item by item.
func holds(_ value: JSONValue?, _ wanted: JSONValue) -> Bool {
    switch wanted {
    case .object(let fields):
        return fields.allSatisfy { holds(value?[camelCased($0.key)] ?? value?[$0.key], $0.value) }
    case .array(let items):
        guard let values = value?.arrayValue, values.count == items.count else { return false }
        return zip(values, items).allSatisfy { holds($0, $1) }
    case .null:
        return value == nil || value == .null
    default:
        // Ids in errors are strings here and numbers in the cases.
        return value == wanted || value?.stringValue == wanted.text
    }
}

extension JSONValue {
    var text: String? {
        switch self {
        case .string(let text): text
        case .number(let number): number.rounded() == number ? String(Int(number)) : String(number)
        default: nil
        }
    }

    var int: Int? { if case .number(let number) = self { Int(number) } else { nil } }
}

func toResponse(_ canned: JSONValue, body: JSONValue? = nil) throws -> HTTPResponse {
    var headers: [String: String] = [:]
    for (name, value) in canned["headers"]?.objectValue ?? [:] { headers[name] = value.stringValue }
    return HTTPResponse(status: canned["status"]?.int ?? 0, headers: headers, body: try JSONEncoder().encode(body ?? canned["body"] ?? .null))
}

/// Holds calls issued together until every one has decided what to do (sent, or
/// started a wait). Nothing is answered before then, so the outcome can't depend
/// on which call the scheduler happened to run first.
actor Barrier {
    private var expected = 1
    private var arrived = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// How many calls the next step issues.
    func expect(_ calls: Int) {
        expected = calls
        arrived = 0
    }

    func arrive() async {
        arrived += 1

        if arrived < expected {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            for continuation in waiting { continuation.resume() }
            waiting = []
        }
    }
}

/// Serves canned responses in order and keeps every request.
final class ServedTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [JSONValue]
    private(set) var bodies: [JSONValue] = []
    private let fill: Bool
    private let barrier: Barrier?

    init(_ responses: [JSONValue], fill: Bool = true, barrier: Barrier? = nil) {
        queue = responses
        self.fill = fill
        self.barrier = barrier
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let sent = try JSONDecoder().decode(JSONValue.self, from: request.body)
        let next: JSONValue? = lock.withLock {
            bodies.append(sent)
            return queue.isEmpty ? nil : queue.removeFirst()
        }

        await barrier?.arrive()

        guard let next else { throw TransportFailure(.network, "no response left") }
        if let kind = next["network"]?.stringValue { throw TransportFailure(kind == "timeout" ? .timeout : .network, kind) }

        guard fill, let data = next["body"]?["data"], let name = sent["operationName"]?.stringValue else { return try toResponse(next) }
        return try toResponse(next, body: .object(["data": asServed(data, operation: name)]))
    }
}
