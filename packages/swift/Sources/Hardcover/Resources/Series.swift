/// One entry in a series: a book at a position. A series can hold more than one
/// book per position (translations, other editions), plus box sets and split volumes.
public typealias SeriesEntry = GetSeriesBooksQuery.BookSeries

/// Series and their books. `canonicalId` is set when a series was merged into
/// another: follow it to the record the site shows.
public struct SeriesResource: Sendable {
    let client: HardcoverClient

    /// A series: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func get(_ id: Int) -> RecordRequest<Series> {
        RecordRequest(client: client, operation: Operations.getSeries, variables: ["id": .int(id)]) { $0["series_by_pk"]?.nonNull }
    }

    /// A series by slug: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func getBySlug(_ slug: String) -> RecordRequest<Series> {
        RecordRequest(client: client, operation: Operations.getSeriesBySlug, variables: ["slug": .string(slug)]) { $0["series"]?[0] }
    }

    /// Series by id, in the order you passed them, and the ids with no series.
    /// A merged series comes back as it is, with `canonicalId`, as from `get`.
    /// One request per 100 ids. Scopes: `read:catalog`.
    public func getMany(_ ids: [Int]) async throws -> Found<Series> {
        try await manyById("series", ids, id: \.id) { ids in
            try await client.request(TypedOperations.getSeriesByIds, variables: ["ids": .ints(ids)]).series
        }
    }

    /// Every entry in the series, in position order; entries without a position
    /// (box sets, mostly) come last. Within a position, the most-read book is
    /// first. Scopes: `read:catalog`.
    public func books(_ seriesId: Int, limit requested: Int = 50, offset: Int = 0) async throws -> Page<SeriesEntry> {
        let limit = capped("book_series", requested)
        let variables: [String: JSONValue] = ["seriesId": .int(seriesId), "limit": .int(limit), "offset": .int(offset)]

        return Page(try await client.request(TypedOperations.getSeriesBooks, variables: variables).book_series, limit: limit, offset: offset)
    }
}
