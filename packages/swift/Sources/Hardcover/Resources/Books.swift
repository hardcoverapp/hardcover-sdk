import Foundation

public typealias Edition = EditionSummary
public typealias EditionWithBook = GetEditionQuery.EditionsByPk
/// A library entry of someone the signed-in user follows, with its reader and any review.
public typealias FriendEntry = GetFriendsForBookQuery.FollowingUserBook.UserBookItem
/// A book another service knows by `externalId`. `editionId` is the exact edition when the mapping names one.
public typealias ExternalMatch = FindBookMappingsQuery.BookMapping

/// Similar books, plus when Hardcover last built the list (nil if it hasn't yet).
public struct SimilarBooks: Sendable {
    public let page: Page<BookSummary>
    public let updatedAt: String?
}

/// A page of fast-growing books, with the days the window actually covers.
public struct BookGrowthPage: Sendable {
    public let page: Page<GrowingBook>
    /// The window's first day (`YYYY-MM-DD`), or nil before there is any data.
    public let since: String?
    /// The snapshot day the ranking was computed from.
    public let asOf: String?
}

/// A fast-growing book, with its reader counts over the window.
public struct GrowingBook: Sendable, Hashable {
    public let book: BookSummary
    /// Readers gained over the window: `currentCount - startCount`.
    public let gained: Int
    public let startCount: Int
    public let currentCount: Int
    /// Readers the day before the window began; nil when there was no snapshot then.
    public let priorCount: Int?
    public let startOn: String
    /// Growth in percent; nil when the book started with no readers.
    public let percent: Double?
    /// The server's ranking score.
    public let score: Double
    /// Readers on each snapshot day in the window, oldest first.
    public let history: [GrowthPoint]
}

/// Readers on one snapshot day.
public struct GrowthPoint: Sendable, Hashable {
    public let date: String
    public let count: Int
}

/// The rolling window growth is counted over.
public enum BookGrowthWindow: String, CaseIterable, Sendable {
    case week, month, year
}

/// Catalog reads.
public struct BooksResource: Sendable {
    let client: HardcoverClient

    /// A book: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func get(_ id: Int) -> RecordRequest<Book> {
        RecordRequest(client: client, operation: Operations.getBook, variables: ["id": .int(id)]) { $0["books_by_pk"]?.nonNull }
    }

    /// A book by its slug: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func getBySlug(_ slug: String) -> RecordRequest<Book> {
        RecordRequest(client: client, operation: Operations.getBookBySlug, variables: ["slug": .string(slug)]) { $0["books"]?[0] }
    }

    /// Books by id, in the order you passed them, and the ids with no book.
    /// One request per 1,000 ids. Scopes: `read:catalog`.
    public func getMany(_ ids: [Int]) async throws -> Found<BookSummary> {
        try await manyById("books", ids, id: \.id) { ids in
            try await client.request(TypedOperations.getBooks, variables: ["ids": .ints(ids)]).books
        }
    }

    /// A book's editions, most-read first. Scopes: `read:catalog`.
    public func editions(_ bookId: Int, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> Page<Edition> {
        let limit = capped("editions", requested)
        let variables: [String: JSONValue] = ["bookId": .int(bookId), "limit": .int(limit), "offset": .int(offset)]

        return Page(try await client.request(TypedOperations.getEditionsForBook, variables: variables).editions, limit: limit, offset: offset)
    }

    /// Editions with exactly these ISBN-13s or ISBN-10s (spaces and hyphens are
    /// fine), each with its book. For anything fuzzier, use search.books.
    /// Scopes: `read:catalog`.
    public func findByIsbn(_ isbns: [String]) async throws -> [FindEditionsByIsbnQuery.Edition] {
        let cleaned = unique(isbns.map(cleanISBN))
        if cleaned.isEmpty { return [] }

        return try await client.request(TypedOperations.findEditionsByIsbn, variables: ["isbns": .strings(cleaned)]).editions
    }

    /// The library entries of people the signed-in user follows, for one book:
    /// who has it, their status and rating, and any review.
    /// Scopes: `read:me:content`, `read:social`.
    public func friends(_ bookId: Int, limit requested: Int = ClientConstants.defaultPageLimit) async throws -> [FriendEntry] {
        let userId = try await client.me.id()
        let variables: [String: JSONValue] = [
            "userId": .int(userId),
            "bookId": .int(bookId),
            "limit": .int(capped("following_user_books", requested)),
        ]

        let rows = try await client.request(TypedOperations.getFriendsForBook, variables: variables).following_user_books
        return rows.compactMap(\.userBook)
    }

    /// An edition by id, with its book. Scopes: `read:catalog`.
    public func edition(_ id: Int) async throws -> EditionWithBook? {
        try await client.request(TypedOperations.getEdition, variables: ["id": .int(id)]).editions_by_pk
    }

    /// Books other services know by these ids, e.g. Goodreads or Open Library
    /// ids from an import. Ids with no match are left out; one id can match
    /// more than one book. Scopes: `read:catalog`.
    public func findByExternalIds(_ platform: Platform, _ ids: [String]) async throws -> [ExternalMatch] {
        let externalIds = unique(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        if externalIds.isEmpty { return [] }

        let variables: [String: JSONValue] = ["platformId": .int(platform.rawValue), "externalIds": .strings(externalIds)]
        return try await client.request(TypedOperations.findBookMappings, variables: variables).book_mappings
    }

    /// Books like this one, most similar first, up to 100 in all. Two requests
    /// when there are books to show. Empty until the site has built the book's
    /// list (`updatedAt` is nil then). Scopes: `read:catalog`.
    public func similar(_ bookId: Int, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> SimilarBooks {
        let limit = capped("books", requested)

        // The book holds its ranked ids; the books themselves are a second read.
        guard let book = try await client.request(TypedOperations.similarBookIds, variables: ["id": .int(bookId)]).books_by_pk else {
            throw NotFoundError("No book \(bookId)", resource: "book", id: String(bookId))
        }

        let ids = book.cachedSimilarBookIds.compactMap { $0 }
        let books = try await getMany(Array(ids.dropFirst(offset).prefix(limit))).items

        return SimilarBooks(
            page: Page(books, limit: limit, offset: offset, hasMore: offset + limit < ids.count),
            updatedAt: book.cachedSimilarBooksUpdatedAt
        )
    }

    /// Books first released between two days (inclusive, `YYYY-MM-DD`), most
    /// readers first. A reissue or translation of an older book isn't included.
    /// Scopes: `read:catalog`.
    public func released(from: String, to: String, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> Page<BookSummary> {
        let limit = capped("books", requested)
        let variables: [String: JSONValue] = ["from": .string(from), "to": .string(to), "limit": .int(limit), "offset": .int(offset)]

        return Page(try await client.request(TypedOperations.releasedBooks, variables: variables).books, limit: limit, offset: offset)
    }

    /// Trending books, in trending order. Two requests: the API returns ids,
    /// then the books are fetched. At most 100 a page. Scopes: `read:catalog`.
    public func trending(_ duration: TrendingDuration = .month, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> Page<BookSummary> {
        let limit = capped("books_trending", requested)
        let variables: [String: JSONValue] = ["duration": .string(duration.rawValue), "limit": .int(limit), "offset": .int(offset)]

        guard let trending = try await client.request(TypedOperations.trendingBookIds, variables: variables).books_trending else {
            throw HardcoverError("books_trending returned no result", operationName: "TrendingBookIds")
        }

        let ids = (trending.ids ?? []).compactMap { $0 }

        // hasMore follows the id page, even if a few of those books no longer exist.
        return Page(try await getMany(ids).items, limit: limit, offset: offset, hasMore: ids.count == limit)
    }

    /// The fastest growing books over a rolling window, ranked by the server:
    /// readers gained, smoothed so a tiny book can't top the list on a few
    /// readers. One request; each entry carries its book.
    ///
    /// `since` and `asOf` are the days the ranking covers. While the server has
    /// less history than the window, a longer window starts from its oldest
    /// snapshot, so it can match a shorter one. At most 100 a page; page on with
    /// `offset`. Scopes: `read:catalog`.
    public func growth(_ window: BookGrowthWindow = .week, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> BookGrowthPage {
        let limit = capped("books_growth", requested)
        let variables: [String: JSONValue] = ["window": .string(window.rawValue), "limit": .int(limit), "offset": .int(offset)]

        guard let ranking = try await client.request(TypedOperations.bookGrowth, variables: variables).books_growth else {
            throw HardcoverError("books_growth returned no result", operationName: "BookGrowth")
        }

        let entries = (ranking.books ?? []).compactMap { $0 }

        // An entry whose book can't be read (removed since the ranking was cached) is skipped.
        let items = entries.compactMap { entry -> GrowingBook? in
            guard let book = entry.book else { return nil }
            return GrowingBook(
                book: book,
                gained: entry.gained,
                startCount: entry.startCount,
                currentCount: entry.currentCount,
                priorCount: entry.priorCount,
                startOn: entry.startOn,
                percent: entry.percent,
                score: entry.score,
                history: (entry.history ?? []).compactMap { $0.map { GrowthPoint(date: $0.date, count: $0.count) } }
            )
        }

        // hasMore follows the ranking page, like trending.
        let page = Page(items, limit: limit, offset: offset, hasMore: entries.count == limit)
        return BookGrowthPage(page: page, since: ranking.since, asOf: ranking.asOf)
    }
}

/// How far back trending counts readers.
public enum TrendingDuration: String, CaseIterable, Sendable {
    case week, month, all
    case threeMonths = "three_month"
    case oneYear = "one_year"
}

// Without blanks or repeats, in order.
private func unique(_ values: [String]) -> [String] {
    var seen: Set<String> = []
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
}
