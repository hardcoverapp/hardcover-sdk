import Hardcover
import Testing

@Suite("catalog (live)", .enabled(if: Live.enabled), .serialized)
struct CatalogLiveTests {
    private let hc = Live.client

    /// Real ids, in two pages because the API returns 100 at most, then reversed
    /// so the order asked for isn't the API's own.
    private func manyIds(_ table: String) async throws -> [Int] {
        var ids: [Int] = []
        for (limit, offset) in [(100, 0), (50, 100)] {
            let page = try await hc.graphql("query Ids { \(table)(limit: \(limit), offset: \(offset), order_by: [{ books_count: desc }, { id: asc }]) { id } }")
            ids += try (page[table]?.arrayValue ?? []).map { try $0.decode([String: Int].self)["id"]! }
        }
        return ids.reversed()
    }

    @Test func manyAuthorsPastTheRowCap() async throws {
        let ids = try await manyIds("authors")
        let found = try await hc.authors.getMany(ids + [2_000_000_000])

        #expect(ids.count == 150)
        #expect(found.items.map(\.id) == ids)
        #expect(found.missing == [2_000_000_000])
        #expect(try await hc.authors.get(ids[120]).full == found.items[120])
    }

    @Test func manySeriesPastTheRowCap() async throws {
        let ids = try await manyIds("series")
        let found = try await hc.series.getMany(ids + [2_000_000_000])

        #expect(found.items.map(\.id) == ids)
        #expect(found.missing == [2_000_000_000])
        #expect(try await hc.series.get(ids[120]).full == found.items[120])
    }

    @Test func conciseMatchesFull() async throws {
        let author = try #require(try await hc.authors.getBySlug("pierce-brown").full)
        #expect(try await hc.authors.get(author.id).concise == author.concise)

        let series = try #require(try await hc.series.getBySlug("red-rising-saga").full)
        #expect(try await hc.series.get(series.id).concise == series.concise)
    }

    @Test func authorToSeriesToEntries() async throws {
        let author = try #require(try await hc.authors.getBySlug("pierce-brown").concise)

        let books = try await hc.authors.books(author.id, limit: 10).items
        #expect(books.map(\.usersCount) == books.map(\.usersCount).sorted(by: >))

        let saga = try #require(try await hc.authors.series(author.id).first { $0.slug == "red-rising-saga" })
        let positions = try await hc.series.books(saga.id).items.compactMap(\.position)
        #expect(positions == positions.sorted())
    }

    @Test func aSequenceWhereEachStepNeedsTheLast() async throws {
        let trending = try await hc.books.trending(limit: 5).items.map(\.id)
        let books = try await hc.books.getMany(trending).items
        let authorIds = Array(Set(books.flatMap { $0.cachedContributors.compactMap { $0.author?.id } }))

        let authors = try await hc.authors.getMany(authorIds)
        #expect(Set(authors.items.map(\.id)).union(authors.missing) == Set(authorIds))
    }

    @Test func growthPagesThroughTheRankingWithEachBookAttached() async throws {
        let first = try await hc.books.growth(limit: 3)
        let next = try await hc.books.growth(limit: 3, offset: 3)

        // A dev database without snapshots has an empty ranking; the page is still well formed.
        #expect(first.page.limit == 3)
        if first.page.items.isEmpty { return }

        #expect(first.asOf?.count == 10)
        #expect(first.page.items.allSatisfy { $0.gained == $0.currentCount - $0.startCount })

        let firstIds = Set(first.page.items.map(\.book.id))
        #expect(next.page.items.allSatisfy { !firstIds.contains($0.book.id) })
    }
}
