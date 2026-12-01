import Foundation

/// The client's view of its rate-limit allowance (spec/03, Pacing and
/// Contention backoff). It decides how long a request waits before going out
/// and how much jitter a 429 earns. It never sends anything itself: the client
/// asks it before and after each request.
actor Allowance {
    struct Options: Sendable {
        /// Wait for the allowance before sending.
        var pace = true
        var now: @Sendable () -> Date
        var sleep: @Sendable (Duration) async throws -> Void
        /// 0 ≤ x < 1, for contention jitter.
        var random: @Sendable () -> Double
    }

    private let options: Options

    /// The most recent rate-limit headers, and when they arrived.
    private(set) var state: RateLimitState?
    private var stateAt = Date.distantPast

    /// Set after waiting out a 429: that wait covered the refill. Cleared by the next headers.
    private var didWaitOut = false

    /// The server answered without rate-limit headers, so there's nothing to pace by.
    private var unreported = false

    /// Cost of requests that have taken their share and haven't been answered yet.
    private var reserved = 0

    /// Requests waiting for the first rate-limit headers (cold start).
    private var waitingForAnswer: [CheckedContinuation<Void, Never>] = []

    /// How many are held like that (for tests).
    var heldBack: Int { waitingForAnswer.count }

    /// 429s in a row, and how many of those were contention.
    private var consecutive429 = 0
    private var contended429 = 0

    init(_ options: Options) {
        self.options = options
    }

    // MARK: Before and after each request

    /// Takes this request's cost from the allowance, waiting first if it's
    /// short. The check and the reservation happen without suspending in
    /// between, so requests sent together queue behind each other instead of
    /// all spending the same remaining units.
    func reserve(_ cost: Int) async throws {
        guard options.pace else {
            reserved += cost
            return
        }

        // Cold start: before any response, the client doesn't know its tier.
        // Send up to the smallest tier's burst, then wait for an answer.
        while isColdAndFull(cost) {
            await withCheckedContinuation { waitingForAnswer.append($0) }
        }

        let wait = waitSeconds(cost)
        reserved += cost
        guard wait > 0 else { return }

        do {
            try await options.sleep(.seconds(wait))
        } catch {
            release(cost)
            throw error
        }
    }

    /// Gives a request's cost back once it's answered, or failed to send.
    func release(_ cost: Int) {
        reserved -= cost

        // Anyone held for the first headers can look again.
        let waiting = waitingForAnswer
        waitingForAnswer = []
        for continuation in waiting { continuation.resume() }
    }

    /// What a response told the client, and whether there had seemed to be room for it.
    struct Answer: Sendable {
        let rateLimit: RateLimitState?
        let hadRoom: Bool
    }

    /// Reads a response's headers, then releases its cost, so waiting requests
    /// see the new numbers.
    func answered(_ headers: [String: String], cost: Int) -> Answer {
        // Before the update: what this client believed, to tell contention from an ordinary 429.
        let hadRoom = hadRoom(for: cost)

        let reported = RateLimitHeaders.parse(headers, now: options.now())
        if let reported {
            state = reported
            stateAt = options.now()
            didWaitOut = false
        } else if state == nil {
            unreported = true
        }

        release(cost)
        return Answer(rateLimit: reported, hadRoom: hadRoom)
    }

    // MARK: 429s

    /// Extra wait on top of a 429's Retry-After. A 429 despite headers showing
    /// room, or a repeat 429, means another client for this user is spending
    /// the shared budget; growing jitter spreads them out. Ordinary 429s add
    /// nothing.
    func contentionJitterSeconds(hadRoom: Bool) -> Double {
        let contended = hadRoom || consecutive429 > 0
        consecutive429 += 1
        guard contended else { return 0 }

        contended429 += 1
        let base = Double(ClientConstants.contentionJitterBaseMs) / 1000
        let cap = Double(ClientConstants.contentionJitterCapMs) / 1000

        return options.random() * min(cap, base * pow(2, Double(contended429)))
    }

    /// A 429 was waited out: don't wait again until new headers arrive.
    func waitedOut() {
        didWaitOut = true
    }

    /// A request succeeded: the 429 streak is over.
    func succeeded() {
        consecutive429 = 0
        contended429 = 0
    }

    // MARK: Internals

    private func hadRoom(for cost: Int) -> Bool {
        guard let remaining = state?.burst?.remaining, !didWaitOut else { return false }

        let reservedByOthers = reserved - cost
        return remaining - reservedByOthers >= cost
    }

    private func isColdAndFull(_ cost: Int) -> Bool {
        let cold = state?.burst == nil && !unreported
        let somethingInFlight = reserved > 0
        let wouldExceed = reserved + cost > ClientConstants.smallestBurstCapacity

        return cold && somethingInFlight && wouldExceed
    }

    // How long this request waits, counting what's already reserved ahead of it.
    private func waitSeconds(_ cost: Int) -> Double {
        guard !didWaitOut, let burst = state?.burst, let remaining = burst.remaining else { return 0 }

        let shortfall = cost - (remaining - reserved)
        guard shortfall > 0 else { return 0 }

        // Empty bucket: at least the announced reset. Partial: time to refill the shortfall.
        let reset = Double(burst.resetSeconds ?? 0)
        let refill = burst.perMinute.map { Double(shortfall) / ($0 / 60) } ?? reset
        let wait = max(remaining == 0 ? reset : 0, refill)

        return wait - options.now().timeIntervalSince(stateAt)
    }
}
