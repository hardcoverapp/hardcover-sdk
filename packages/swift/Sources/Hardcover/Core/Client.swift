import Foundation

/// The Hardcover API client. Personal access token or OAuth access token only
/// for now; OAuth sessions, batching and most resources are not ported yet.
public final class HardcoverClient: Sendable {
    public struct Options: Sendable {
        public var environment: HardcoverEnvironment = .prod
        /// Overrides the environment's GraphQL endpoint.
        public var endpoint: URL?
        public var transport: (any Transport)?
        public var maxRetries: Int = ClientConstants.maxRetries
        /// Sent as the User-Agent, as given, instead of the SDK's own. The SDK
        /// still names itself in its client header.
        public var userAgent: String?
        public var onWarning: @Sendable (String) -> Void = { print($0) }
        /// Wait for the rate-limit allowance before sending.
        public var pace = true
        /// Injectable for tests (a fake clock and fixed jitter).
        public var now: @Sendable () -> Date = { Date() }
        public var random: @Sendable () -> Double = { Double.random(in: 0..<1) }
        public var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

        public init() {}
    }

    public let endpoint: URL
    private let token: String
    private let transport: any Transport
    private let maxRetries: Int
    private let userAgent: String
    private let sdkUserAgent: String
    let allowance: Allowance
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(token: String?, options: Options = Options()) throws {
        guard let endpoint = options.endpoint ?? options.environment.graphql else {
            throw HardcoverError("The environment has no GraphQL endpoint")
        }
        self.endpoint = endpoint
        self.token = try normalizeToken(token, warn: options.onWarning)
        self.transport = options.transport ?? URLSessionTransport()
        self.maxRetries = options.maxRetries
        self.sleep = options.sleep

        self.allowance = Allowance(.init(pace: options.pace, now: options.now, sleep: options.sleep, random: options.random))

        self.sdkUserAgent = ClientConstants.userAgentFormat
            .replacingOccurrences(of: "{language}", with: "swift")
            .replacingOccurrences(of: "{version}", with: HardcoverSDK.version)
        self.userAgent = options.userAgent ?? sdkUserAgent
    }

    // MARK: Resources

    public var me: MeResource { MeResource(client: self) }
    public var books: BooksResource { BooksResource(client: self) }
    public var authors: AuthorsResource { AuthorsResource(client: self) }
    public var series: SeriesResource { SeriesResource(client: self) }

    let meCache = MeCache()

    /// Rate-limit state from the most recent response that carried headers.
    public var rateLimit: RateLimitState? {
        get async { await allowance.state }
    }

    /// Runs a shared operation, e.g. `client.request(Operations.me)`.
    public func request(_ operation: Operation, variables: [String: JSONValue] = [:]) async throws -> JSONValue {
        try await execute(query: operation.document, variables: variables, name: operation.name, isMutation: operation.kind == .mutation)
    }

    /// Runs a shared operation and decodes its generated type, e.g.
    /// `try await client.request(TypedOperations.me).me.first?.username`.
    public func request<Result>(_ typed: TypedOperation<Result>, variables: [String: JSONValue] = [:]) async throws -> Result {
        let data = try await request(typed.operation, variables: variables)
        return try decode(Result.self, from: data, operation: typed.operation)
    }

    func decode<Result: Decodable>(_ type: Result.Type, from data: JSONValue, operation: Operation) throws -> Result {
        do {
            return try data.decode(type)
        } catch {
            throw HardcoverError("Couldn't decode \(operation.name): \(error)", operationName: operation.name, underlying: error)
        }
    }

    /// Escape hatch: any query the token's scopes allow, with the same auth, retries and errors.
    public func graphql(_ query: String, variables: [String: JSONValue] = [:]) async throws -> JSONValue {
        let isMutation = query.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("mutation")
        return try await execute(query: query, variables: variables, name: nil, isMutation: isMutation)
    }

    private func execute(query: String, variables: [String: JSONValue], name: String?, isMutation: Bool) async throws -> JSONValue {
        var body: [String: JSONValue] = ["query": .string(query), "variables": .object(variables)]
        if let name { body["operationName"] = .string(name) }
        let request = HTTPRequest(
            url: endpoint,
            headers: [
                "authorization": "Bearer \(token)",
                "content-type": "application/json",
                "accept": "application/json",
                "user-agent": userAgent,
                ClientConstants.clientHeaderName: sdkUserAgent,
            ],
            body: try JSONEncoder().encode(JSONValue.object(body))
        )

        let cost = RequestCost.of(query)

        for attempt in 0... {
            let canRetry = attempt < maxRetries

            try await allowance.reserve(cost)

            let response: HTTPResponse
            do {
                response = try await transport.send(request)
            } catch let failure as TransportFailure {
                await allowance.release(cost)

                // Mutations are never retried after a dropped connection: they may have run.
                if !isMutation && canRetry {
                    try await sleep(.milliseconds(backoffMs(attempt)))
                    continue
                }
                switch failure.kind {
                case .timeout: throw TimeoutError("Request timed out: \(failure.message)", mayHaveSucceeded: isMutation, operationName: name, underlying: failure)
                case .network: throw NetworkError("Network failure: \(failure.message)", mayHaveSucceeded: isMutation, operationName: name, underlying: failure)
                }
            } catch {
                // A bug in a custom transport, or a cancelled task: surface it.
                await allowance.release(cost)
                throw error
            }

            let answer = await allowance.answered(response.headers, cost: cost)

            let payload = Responses.parse(response.body)
            guard let failure = Responses.classify(response, payload, rateLimit: answer.rateLimit, operationName: name) else {
                await allowance.succeeded()
                return try Responses.toData(payload, status: response.status, operationName: name)
            }

            if let rateLimit = failure as? RateLimitError, rateLimit.window == .burst, canRetry {
                // Plus jitter when another client is spending the same allowance.
                let jitter = await allowance.contentionJitterSeconds(hadRoom: answer.hadRoom)
                try await sleep(.seconds(rateLimit.retryAfterSeconds + jitter))
                await allowance.waitedOut()
                continue
            }

            if failure is ServerError || failure is TimeoutError, !isMutation, canRetry {
                try await sleep(.milliseconds(backoffMs(attempt)))
                continue
            }

            throw failure
        }
        fatalError("unreachable")
    }

    private func backoffMs(_ attempt: Int) -> Int {
        let waits = ClientConstants.networkBackoffMs
        return waits[min(attempt, waits.count - 1)]
    }
}
