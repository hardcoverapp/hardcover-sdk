/// One page of a limit/offset list. `hasMore` is a heuristic: a full page means
/// there may be more. `limit` is the page size the request used, which is lower
/// than the one you asked for when that's over the API's cap for the list.
public struct Page<Item: Sendable>: Sendable {
    public let items: [Item]
    public let limit: Int
    public let offset: Int
    public let hasMore: Bool

    init(_ items: [Item], limit: Int, offset: Int, hasMore: Bool? = nil) {
        self.items = items
        self.limit = limit
        self.offset = offset
        self.hasMore = hasMore ?? (items.count == limit)
    }
}

/// The page size to ask for: the one requested, or the API's cap for the query.
/// The API cuts a larger limit to the cap without an error, so asking for more
/// would return a short page that looks like the last one.
func capped(_ query: String, _ requested: Int) -> Int {
    min(requested, ClientConstants.rowCaps[query] ?? requested)
}
