import Foundation
import Testing
@testable import Hardcover

// Runs shared/conformance/resources/*.json for the resources ported so far, and
// shared/conformance/fields.json (field selection). Each case calls one method
// with JSON arguments and checks the requests sent and the value returned.
private let ported = ["books", "authors", "series", "me"]

private let resourceCases: [JSONValue] = ported.flatMap { name -> [JSONValue] in
    let path = "conformance/resources/\(name).json"
    guard FileManager.default.fileExists(atPath: sharedDir.appendingPathComponent(path).path) else { return [] }
    return loadJSON(path).arrayValue ?? []
}
private let fieldCases = loadJSON("conformance/fields.json").arrayValue!

private func client(_ transport: any Transport) throws -> HardcoverClient {
    var options = HardcoverClient.Options()
    options.transport = transport
    options.sleep = { _ in }
    return try HardcoverClient(token: "hc_pat_test", options: options)
}

/// Calls the method a case names. A new one fails the case until it's added here.
private func call(_ hc: HardcoverClient, _ method: String, _ args: [JSONValue]) async throws -> Any? {
    let options = args.last?.objectValue ?? [:]
    let limit = options["limit"]?.int ?? ClientConstants.defaultPageLimit
    let offset = options["offset"]?.int ?? 0
    func strings(_ value: JSONValue?) -> [String] { value?.arrayValue?.compactMap(\.text) ?? [] }

    switch method {
    case "books.get": return try await hc.books.get(args[0].int!).full
    case "books.getBySlug": return try await hc.books.getBySlug(args[0].stringValue!).full
    case "books.getMany": return try await hc.books.getMany(args[0].arrayValue!.compactMap(\.int))
    case "authors.get": return try await hc.authors.get(args[0].int!).full
    case "authors.getBySlug": return try await hc.authors.getBySlug(args[0].stringValue!).full
    case "authors.getMany": return try await hc.authors.getMany(args[0].arrayValue!.compactMap(\.int))
    case "authors.books": return try await hc.authors.books(args[0].int!, limit: limit, offset: offset)
    case "authors.series": return try await hc.authors.series(args[0].int!)
    case "series.get": return try await hc.series.get(args[0].int!).full
    case "series.getBySlug": return try await hc.series.getBySlug(args[0].stringValue!).full
    case "series.getMany": return try await hc.series.getMany(args[0].arrayValue!.compactMap(\.int))
    case "series.books": return try await hc.series.books(args[0].int!, limit: options["limit"]?.int ?? 50, offset: offset)
    case "books.editions": return try await hc.books.editions(args[0].int!, limit: limit, offset: offset)
    case "books.findByIsbn": return try await hc.books.findByIsbn(strings(args[0]))
    case "books.friends": return try await hc.books.friends(args[0].int!, limit: limit)
    case "books.edition": return try await hc.books.edition(args[0].int!)
    case "books.findByExternalIds": return try await hc.books.findByExternalIds(Platform(rawValue: args[0].int!)!, strings(args[1]))
    case "books.released": return try await hc.books.released(from: options["from"]!.stringValue!, to: options["to"]!.stringValue!, limit: limit, offset: offset)
    case "books.trending":
        let duration = options["duration"]?.stringValue.flatMap(TrendingDuration.init) ?? .month
        return try await hc.books.trending(duration, limit: limit, offset: offset)
    case "books.similar":
        let similar = try await hc.books.similar(args[0].int!, limit: limit, offset: offset)
        // The shared cases have the page and updatedAt side by side.
        guard case .object(var page) = reflect(similar.page) else { return nil }
        page["updatedAt"] = similar.updatedAt.map(JSONValue.string) ?? .null
        return JSONValue.object(page)
    case "books.growth":
        let window = options["window"]?.stringValue.flatMap(BookGrowthWindow.init) ?? .week
        let growth = try await hc.books.growth(window, limit: limit, offset: offset)
        // The shared cases have the page, since and asOf side by side.
        guard case .object(var page) = reflect(growth.page) else { return nil }
        page["since"] = growth.since.map(JSONValue.string) ?? .null
        page["asOf"] = growth.asOf.map(JSONValue.string) ?? .null
        return JSONValue.object(page)
    case "me.get": return try await hc.me.get(refresh: options["refresh"] == .bool(true))
    case "me.id": return try await hc.me.id()
    case "me.forget": await hc.me.forget(); return nil
    default:
        Issue.record("\(method) isn't in the runner")
        return nil
    }
}

@Test("resources", arguments: resourceCases.map { $0["id"]!.stringValue! })
func resourceCase(_ id: String) async throws {
    let spec = resourceCases.first { $0["id"]?.stringValue == id }!
    if spec["pending"]?.arrayValue?.contains("swift") == true { return }

    let transport = ServedTransport(spec["responses"]?.arrayValue ?? [])
    let hc = try client(transport)

    let calls = spec["calls"]?.arrayValue ?? [spec]
    let concurrent = spec["concurrent"] == .bool(true)
    var outcome: Result<JSONValue, any Error> = .success(.null)

    if concurrent {
        outcome = await Result {
            try await withThrowingTaskGroup(of: (Int, JSONValue).self) { group in
                for (i, one) in calls.enumerated() {
                    group.addTask { (i, reflect(try await call(hc, one["method"]!.stringValue!, one["args"]?.arrayValue ?? []) as Any)) }
                }
                return .array(try await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1))
            }
        }
    } else {
        var results: [JSONValue] = []
        outcome = await Result {
            for one in calls { results.append(reflect(try await call(hc, one["method"]!.stringValue!, one["args"]?.arrayValue ?? []) as Any)) }
            return spec["calls"] == nil ? results[0] : .array(results)
        }
    }

    let expect = spec["expect"]!
    let sent = transport.bodies.map { ["operationName": $0["operationName"] ?? .null, "variables": $0["variables"] ?? .object([:])] as JSONValue }
    #expect(sent == expect["requests"]?.arrayValue?.map { ["operationName": $0["operationName"]!, "variables": $0["variables"]!] }, "requests")

    if let wanted = expect["error"]?.stringValue {
        guard case .failure(let error) = outcome else { Issue.record("expected \(wanted)"); return }
        let hardcoverError = try #require(error as? HardcoverError)
        #expect(hardcoverErrorName(hardcoverError) == wanted)
        for (field, value) in expect["fields"]?.objectValue ?? [:] { #expect(holds(reflect(hardcoverError)[field], value), "\(field)") }
        return
    }

    let value = try outcome.get()
    if let wanted = expect["result"] {
        #expect(holds(value, wanted) || holds(value.arrayValue?.last, wanted), "result: \(value)")
    }
}

// MARK: Field selection

@Test("fields", arguments: fieldCases.map { $0["id"]!.stringValue! })
func fieldCase(_ id: String) async throws {
    let spec = fieldCases.first { $0["id"]?.stringValue == id }!
    let transport = ServedTransport([["status": 200, "body": ["data": ["books_by_pk": nil, "books": []]]]], fill: false)
    let hc = try client(transport)

    let args = spec["args"]!.arrayValue!
    let request = spec["method"]?.stringValue == "books.get" ? hc.books.get(args[0].int!) : hc.books.getBySlug(args[0].stringValue!)

    let paths: [String: PartialKeyPath<Book>] = ["title": \.title, "description": \.description, "contributions": \.contributions]
    switch spec["select"]! {
    case .string: _ = try await request.concise
    case .array(let names) where names.count == 2:
        _ = try await request.fields(paths[names[0].stringValue!]!, paths[names[1].stringValue!]!)
    default: Issue.record("unexpected select")
    }

    let body = try #require(transport.bodies.first)
    let expect = spec["expect"]!
    #expect(body["operationName"] == expect["operationName"])
    #expect(body["variables"] == expect["variables"])

    // Which fields, in any order: their order changes nothing about the answer.
    #expect(topLevelFields(of: body["query"]!.stringValue!).sorted() == expect["fields"]?.arrayValue?.compactMap(\.stringValue).sorted())
}

/// The API's names for the fields directly inside the query's root field.
private func topLevelFields(of query: String) -> [String] {
    var depth = 0
    var names: [String] = []

    for line in query.split(separator: "\n") {
        if depth == 2, let field = line.split(whereSeparator: { " ({".contains($0) }).first(where: { !$0.hasSuffix(":") }), field != "}" {
            names.append(String(field))
        }
        depth += line.filter { $0 == "{" }.count - line.filter { $0 == "}" }.count
        if depth == 0, !names.isEmpty { break }
    }
    return names
}

private func serving(_ book: JSONValue) throws -> RecordRequest<Book> {
    try client(ServedTransport([["status": 200, "body": ["data": ["books_by_pk": book]]]], fill: false)).books.get(7)
}

@Test func aFieldThatWasAskedForKeepsItsTypeAndNil() async throws {
    let book = try #require(try await serving(["title": "Book 7", "description": nil]).fields(\.title, \.description))

    #expect(try book.title == "Book 7")
    #expect(try book.description == nil) // the API's null, not "not loaded"
    #expect(book.isLoaded(\.description))
}

@Test func aFieldThatWasntAskedForThrows() async throws {
    let book = try #require(try await serving(["title": "Book 7"]).fields(\.title))

    #expect(!book.isLoaded(\.pages))
    #expect(throws: FieldNotLoaded.self) { try book.pages }
}

@Test func aMissingRecordIsNil() async throws {
    #expect(try await serving(.null).fields(\.title) == nil)
    #expect(try await serving(.null).concise == nil)
    #expect(try await serving(.null).full == nil)
}

@Test func conciseIsAPlainStructWithOnlyTheConciseFields() async throws {
    let json: JSONValue = ["id": 7, "slug": "book-7", "title": "Book 7", "cachedImage": ["url": "https://example.com/7.jpg"], "cachedContributors": []]
    let book = try #require(try await serving(json).concise)

    // No `try`: every field was asked for.
    #expect(book.id == 7)
    #expect(book.title == "Book 7")
    #expect(book.cachedImage.url == "https://example.com/7.jpg")
    #expect(Mirror(reflecting: book).children.compactMap(\.label).sorted() == Book.selectableFields.filter(\.concise).map(\.name).sorted())
}

@Test func ratingsAreLowestFirst() throws {
    let ratings = try ([["rating": 5, "count": 2], ["rating": 0.5, "count": 1]] as JSONValue).decode(RatingsDistribution.self)
    #expect(ratings.map(\.rating) == [0.5, 5])
}
