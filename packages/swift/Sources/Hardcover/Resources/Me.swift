/// The token's user. Fetched once per client and shared by resources that need
/// the user id.
public struct MeResource: Sendable {
    let client: HardcoverClient

    /// Concurrent callers share one request. Leaves out `email` and
    /// `librarian_roles`, which need their own scopes.
    /// Scopes: `read:me:content` (any `read:me` scope works).
    public func get(refresh: Bool = false) async throws -> Me {
        try await client.meCache.user(refresh: refresh) {
            guard let user = try await client.request(TypedOperations.me).me.first else {
                throw HardcoverError("The API returned no user for this token")
            }
            return user
        }
    }

    /// Drops the cached user, so the next call asks the server. Scopes: none (no request).
    public func forget() async {
        await client.meCache.forget()
    }

    /// Scopes: `read:me:content`.
    public func id() async throws -> Int {
        try await get().id
    }
}

actor MeCache {
    private var loading: Task<Me, any Error>?

    func user(refresh: Bool, _ fetch: @escaping @Sendable () async throws -> Me) async throws -> Me {
        if loading == nil || refresh { loading = Task { try await fetch() } }
        let current = loading!

        do {
            return try await current.value
        } catch {
            // Don't keep a failure; a newer load may already have replaced it.
            if loading == current { loading = nil }
            throw error
        }
    }

    func forget() { loading = nil }
}
