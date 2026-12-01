/// Records read by id, and the ids the API had nothing for.
public struct Found<Item: Sendable>: Sendable {
    /// In the order you passed their ids.
    public let items: [Item]

    /// Ids the API answered without a record for, each once. That isn't an
    /// error. A request that fails throws instead, so an id is never here
    /// because of a dropped connection.
    public let missing: [Int]
}

/// Looks records up by id. Each id is asked for once, at most the query's row
/// cap at a time: the API cuts a longer answer without an error, and the ids it
/// cut would look like missing ones.
func manyById<Item: Sendable>(
    _ query: String,
    _ ids: [Int],
    id: (Item) -> Int,
    fetch: ([Int]) async throws -> [Item]
) async throws -> Found<Item> {
    var seen: Set<Int> = []
    let distinct = ids.filter { seen.insert($0).inserted }
    let cap = ClientConstants.rowCaps[query] ?? max(distinct.count, 1)

    var byId: [Int: Item] = [:]
    for start in stride(from: 0, to: distinct.count, by: cap) {
        let batch = Array(distinct[start..<min(start + cap, distinct.count)])
        for item in try await fetch(batch) { byId[id(item)] = item }
    }

    // The API returns them in its own order; put them back in the caller's.
    return Found(items: ids.compactMap { byId[$0] }, missing: distinct.filter { byId[$0] == nil })
}
