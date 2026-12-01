import Hardcover
import Testing

@Suite("books (live)", .enabled(if: Live.enabled), .serialized)
struct BooksLiveTests {
    private let hc = Live.client

    private func projectHailMary() async throws -> Book {
        try #require(try await hc.books.getBySlug("project-hail-mary").full)
    }

    @Test func meIsTheTokensUser() async throws {
        let me = try await hc.me.get()
        #expect(me.id > 0)
        #expect(try await hc.me.id() == me.id)
    }

    @Test func getGetBySlugAndGetManyAgree() async throws {
        let bySlug = try await projectHailMary()
        #expect(bySlug.title == "Project Hail Mary")

        let byId = try #require(try await hc.books.get(bySlug.id).full)
        #expect(byId == bySlug)
        #expect(byId.contributions.contains { $0.author?.name == "Andy Weir" })

        let trending = try await hc.books.trending(limit: 3)
        let ids = ([bySlug.id] + trending.items.map(\.id)).reversed().map { $0 }
        let found = try await hc.books.getMany(ids + [2_000_000_000])
        #expect(found.items.map(\.id) == ids)
        #expect(found.missing == [2_000_000_000])
    }

    @Test func conciseAndFieldsMatchFull() async throws {
        let full = try await projectHailMary()

        let concise = try #require(try await hc.books.get(full.id).concise)
        #expect(concise == full.concise)

        let some = try #require(try await hc.books.get(full.id).fields(\.description, \.contributions, \.bookSeries))
        #expect(try some.description == full.description)
        #expect(try some.contributions == full.contributions)
        #expect(try some.bookSeries == full.bookSeries)
        #expect(!some.isLoaded(\.title))
    }

    @Test func everyFieldCanBeAskedForAlone() async throws {
        let id = try await projectHailMary().id
        for field in Book.selectableFields {
            let book = try #require(try await hc.books.get(id).fields(field.path))
            #expect(book.isLoaded(field.path))
        }
    }

    @Test func aMissingBookIsNil() async throws {
        #expect(try await hc.books.get(2_000_000_000).full == nil)
        #expect(try await hc.books.get(2_000_000_000).concise == nil)
    }

    @Test func editionsAndFindByIsbnAgree() async throws {
        let editions = try await hc.books.editions(try await projectHailMary().id, limit: 10).items
        let edition = try #require(editions.first { $0.isbn13?.isEmpty == false })
        let isbn = edition.isbn13!

        let found = try await hc.books.findByIsbn([" \(isbn.prefix(3))-\(isbn.dropFirst(3)) "])
        #expect(found.map(\.id).contains(edition.id))
        #expect(try await hc.books.edition(edition.id)?.id == edition.id)
    }

    @Test func trendingReleasedAndFriendsDecode() async throws {
        #expect(try await !hc.books.trending(.all, limit: 5).items.isEmpty)
        _ = try await hc.books.released(from: "2024-01-01", to: "2024-01-31", limit: 5)
        _ = try await hc.books.friends(try await projectHailMary().id)
        _ = try await hc.books.similar(try await projectHailMary().id, limit: 3)
    }

    @Test func aRealResponseCarriesRateLimits() async throws {
        _ = try await hc.books.get(1).concise
        #expect(await hc.rateLimit?.burst?.remaining != nil)
    }
}
