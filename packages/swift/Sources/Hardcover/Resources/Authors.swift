/// Authors and their books. `canonicalId` is set when an author was merged into
/// another: follow it to the record the site shows.
public struct AuthorsResource: Sendable {
    let client: HardcoverClient

    /// An author: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func get(_ id: Int) -> RecordRequest<Author> {
        RecordRequest(client: client, operation: Operations.getAuthor, variables: ["id": .int(id)]) { $0["authors_by_pk"]?.nonNull }
    }

    /// An author by slug: `.full`, `.concise` or `.fields(…)`. Scopes: `read:catalog`.
    public func getBySlug(_ slug: String) -> RecordRequest<Author> {
        RecordRequest(client: client, operation: Operations.getAuthorBySlug, variables: ["slug": .string(slug)]) { $0["authors"]?[0] }
    }

    /// Authors by id, in the order you passed them, and the ids with no author.
    /// A merged author comes back as it is, with `canonicalId`, as from `get`.
    /// One request per 100 ids. Scopes: `read:catalog`.
    public func getMany(_ ids: [Int]) async throws -> Found<Author> {
        try await manyById("authors", ids, id: \.id) { ids in
            try await client.request(TypedOperations.getAuthors, variables: ["ids": .ints(ids)]).authors
        }
    }

    /// Books the author has a credit on (writing, narrating, illustrating, …),
    /// most readers first. Each book appears once. Scopes: `read:catalog`.
    public func books(_ authorId: Int, limit requested: Int = ClientConstants.defaultPageLimit, offset: Int = 0) async throws -> Page<BookSummary> {
        let limit = capped("books", requested)
        let variables: [String: JSONValue] = ["authorId": .int(authorId), "limit": .int(limit), "offset": .int(offset)]

        return Page(try await client.request(TypedOperations.getAuthorBooks, variables: variables).books, limit: limit, offset: offset)
    }

    /// Series with at least one of the author's books, by name. Scopes: `read:catalog`.
    public func series(_ authorId: Int) async throws -> [SeriesSummary] {
        try await client.request(TypedOperations.getAuthorSeries, variables: ["authorId": .int(authorId)]).series
    }
}
