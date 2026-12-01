import Foundation

/// A record whose reads can ask for some of its fields (shared/fields.json).
public protocol Selectable: Decodable, Sendable {
    /// What a list row needs to show the record and open it.
    associatedtype Concise: Decodable & Sendable

    /// The shared fragment `full` asks for, which a selection replaces.
    static var fragmentName: String { get }
    static var selectableFields: [SelectableField<Self>] { get }
}

/// One field a read can ask for.
public struct SelectableField<Record>: @unchecked Sendable {
    let name: String
    public let path: PartialKeyPath<Record>
    /// The GraphQL this field adds to a request, and the fragments that needs.
    let selection: String
    let fragments: [String]
    let concise: Bool
    let decode: @Sendable (JSONValue) throws -> any Sendable

    init<Value: Decodable & Sendable>(
        _ name: String,
        _ path: KeyPath<Record, Value>,
        selection: String,
        fragments: [String],
        concise: Bool = false
    ) {
        self.name = name
        self.path = path
        self.selection = selection
        self.fragments = fragments
        self.concise = concise
        self.decode = { try $0.decode(Value.self) }
    }
}

/// Reading a field the request didn't ask for. It isn't nil: nil is the API's answer.
public struct FieldNotLoaded: Error, Sendable, CustomStringConvertible {
    public let field: String
    public var description: String { "\(field) wasn't requested. Add it to .fields(…), or use .full." }
}

/// A record with only the fields `.fields(…)` asked for. Each keeps its own type;
/// reading one that wasn't asked for throws `FieldNotLoaded`.
///
/// ```swift
/// let book = try await hc.books.get(123).fields(\.title, \.description)
/// try book?.title        // String?
/// try book?.pages        // throws FieldNotLoaded
/// ```
@dynamicMemberLookup
public struct Partial<Record: Selectable>: Sendable {
    private let values: [String: any Sendable]

    init(_ json: JSONValue, fields: [SelectableField<Record>]) throws {
        var values: [String: any Sendable] = [:]
        for field in fields { values[field.name] = try field.decode(json[field.name] ?? .null) }
        self.values = values
    }

    public subscript<Value>(dynamicMember path: KeyPath<Record, Value>) -> Value {
        get throws {
            let name = Record.selectableFields.first { $0.path == path }?.name
            // Find the value before casting: a missing one would cast to a nil Value.
            guard let name, let stored = values[name], let value = stored as? Value else {
                throw FieldNotLoaded(field: name ?? "\(path)")
            }
            return value
        }
    }

    /// Whether the request asked for this field.
    public func isLoaded(_ path: PartialKeyPath<Record>) -> Bool {
        Record.selectableFields.contains { $0.path == path && values[$0.name] != nil }
    }
}

/// A read of one record, sent when you say how much of it you want:
/// `.full`, `.concise` (what a list row needs) or `.fields(…)`. The request asks
/// the API for exactly that.
public struct RecordRequest<Record: Selectable>: Sendable {
    let client: HardcoverClient
    let operation: Operation
    let variables: [String: JSONValue]
    /// The record in the response's data, or nil when there's none.
    let record: @Sendable (JSONValue) -> JSONValue?

    /// Every field. Nil when there's no such record.
    public var full: Record? {
        get async throws {
            try await send(operation).map { try client.decode(Record.self, from: $0, operation: operation) }
        }
    }

    /// What a list row needs to show the record and open it.
    public var concise: Record.Concise? {
        get async throws {
            let selected = operation.selecting(Record.selectableFields.filter(\.concise), insteadOf: Record.fragmentName)
            return try await send(selected).map { try client.decode(Record.Concise.self, from: $0, operation: operation) }
        }
    }

    /// Only these fields, e.g. `.fields(\.title, \.description)`.
    public func fields(_ first: PartialKeyPath<Record>, _ rest: PartialKeyPath<Record>...) async throws -> Partial<Record>? {
        let wanted = try ([first] + rest).map { path in
            guard let field = Record.selectableFields.first(where: { $0.path == path }) else {
                throw HardcoverError("\(path) can't be requested on its own; ask for the field it's inside")
            }
            return field
        }

        return try await selecting(wanted)
    }

    private func selecting(_ fields: [SelectableField<Record>]) async throws -> Partial<Record>? {
        let selected = operation.selecting(fields, insteadOf: Record.fragmentName)
        guard let json = try await send(selected) else { return nil }

        do {
            return try Partial(json, fields: fields)
        } catch {
            throw HardcoverError("Couldn't decode \(operation.name): \(error)", operationName: operation.name, underlying: error)
        }
    }

    private func send(_ operation: Operation) async throws -> JSONValue? {
        record(try await client.request(operation, variables: variables))
    }
}

extension Operation {
    /// This operation with a fragment's place taken by chosen fields.
    func selecting<Record>(_ fields: [SelectableField<Record>], insteadOf fragment: String) -> Operation {
        // The operation comes first in its document, then the fragments it reaches.
        let definition = document.components(separatedBy: "\n\nfragment ")[0]
        let selections = fields.map(\.selection).joined(separator: "\n")
        let needed = Set(fields.flatMap(\.fragments)).sorted().compactMap { SelectionFragments.all[$0] }

        let query = definition.replacingOccurrences(of: "...\(fragment)", with: selections)
        return Operation(name: name, kind: kind, document: ([query] + needed).joined(separator: "\n\n"))
    }
}
