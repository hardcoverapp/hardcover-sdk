import Foundation
import Testing
@testable import Hardcover

// Runs shared/conformance/client.json: pacing and retries over time, with calls
// issued together. Batching isn't ported yet, so its cases are left out.
private let clientCases = loadJSON("conformance/client.json").arrayValue!.filter { !$0["id"]!.stringValue!.hasPrefix("batching/") }

/// Each sleep records its length and returns once its step's calls have all decided;
/// time then jumps to when that sleep would have ended, never backwards.
private final class Clock: @unchecked Sendable {
    let barrier = Barrier()
    private let lock = NSLock()
    private var time = 1_000.0
    private var sleeps: [Double] = []

    var now: Date { lock.withLock { Date(timeIntervalSince1970: time) } }
    var slept: [Double] { lock.withLock { sleeps } }

    func advance(_ seconds: Double) { lock.withLock { time += seconds } }

    func sleep(_ duration: Duration) async throws {
        let (whole, atto) = duration.components
        let seconds = Double(whole) + Double(atto) / 1e18

        let wakeAt = lock.withLock {
            sleeps.append((seconds * 1e6).rounded() / 1e6)
            return time + seconds
        }
        await barrier.arrive()
        lock.withLock { time = max(time, wakeAt) }
    }
}

/// Requests wait until the test answers them.
private final class HeldTransport: Transport, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<HTTPResponse, Never>] = []
    private var sent: [JSONValue] = []

    var held: Int { lock.withLock { waiting.count } }
    var bodies: [JSONValue] { lock.withLock { sent } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let body = try JSONDecoder().decode(JSONValue.self, from: request.body)
        return await withCheckedContinuation { continuation in
            lock.withLock {
                sent.append(body)
                waiting.append(continuation)
            }
        }
    }

    func answer(_ response: HTTPResponse) {
        lock.withLock { waiting.removeFirst() }.resume(returning: response)
    }
}

/// How many calls are still to finish.
private final class Outstanding: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var count: Int { lock.withLock { calls } }
    func add(_ n: Int) { lock.withLock { calls += n } }
}

private typealias Outcome = Result<JSONValue, any Error>

@Test("client.json", .timeLimit(.minutes(1)), arguments: clientCases.map { $0["id"]!.stringValue! })
func clientCase(_ id: String) async throws {
    let spec = clientCases.first { $0["id"]?.stringValue == id }!
    var responses = spec["responses"]!.arrayValue!

    let clock = Clock()
    let held = spec["transport"]?.stringValue == "held" ? HeldTransport() : nil
    let served = ServedTransport(responses, fill: false, barrier: clock.barrier)

    var options = HardcoverClient.Options()
    options.transport = held ?? served
    options.now = { clock.now }
    options.sleep = { try await clock.sleep($0) }
    if case .number(let random)? = spec["random"] { options.random = { random } }
    if let retries = spec["client"]?["maxRetries"]?.int { options.maxRetries = retries }
    if spec["client"]?["pace"] == .bool(false) { options.pace = false }
    let hc = try HardcoverClient(token: "hc_pat_conformance", options: options)

    let send: @Sendable (JSONValue) async -> Outcome = { call in
        let variables = call["variables"]?.objectValue ?? [:]
        return await Outcome {
            if call["op"]?.stringValue == "raw" { return try await hc.graphql(call["query"]!.stringValue!, variables: variables) }
            return try await hc.request(try #require(Operations.all[call["op"]!.stringValue!]), variables: variables)
        }
    }

    let steps = spec["steps"]!.arrayValue!
    let outstanding = Outstanding()
    // The held cases are a single step of calls issued together.
    if held != nil { outstanding.add(steps[0]["together"]!.arrayValue!.count) }

    let running = Task { () -> [Outcome] in
        var outcomes: [Outcome] = []
        for step in steps {
            if case .number(let seconds)? = step["advanceSeconds"] {
                clock.advance(seconds)
            } else if let together = step["together"]?.arrayValue {
                await clock.barrier.expect(together.count)
                outcomes += await withTaskGroup(of: (Int, Outcome).self) { group in
                    for (i, call) in together.enumerated() { 
                        group.addTask {
                            let outcome = await send(call)
                            outstanding.add(-1)
                            return (i, outcome)
                        }
                    }
                    return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
                }
            } else {
                await clock.barrier.expect(1)
                outcomes.append(await send(step))
            }
        }
        return outcomes
    }

    // A held transport answers one request at a time, oldest first, once the
    // client has settled, and records how many were waiting each time.
    var inFlight: [Int] = []
    if let held {
        while true {
            // Settled: every unfinished call is either in flight or held back.
            while held.held + (await hc.allowance.heldBack) != outstanding.count { await Task.yield() }
            if outstanding.count == 0 { break }

            inFlight.append(held.held)
            if held.held == 0 { Issue.record("calls held back with nothing in flight"); return }
            held.answer(try toResponse(responses.removeFirst()))
        }
    }
    let outcomes = await running.value

    let expect = spec["expect"]!
    let names = (held?.bodies ?? served.bodies).map { $0["operationName"] ?? .null }
    if let wanted = expect["requests"]?.arrayValue { #expect(names == wanted, "requests") }
    // Calls issued together reserve in no fixed order, so neither are their waits.
    if let wanted = expect["sleptSeconds"]?.arrayValue {
        #expect(clock.slept.sorted() == wanted.compactMap { try? $0.decode(Double.self) }.sorted(), "sleptSeconds")
    }
    if let wanted = expect["inFlight"]?.arrayValue { #expect(inFlight == wanted.compactMap(\.int), "inFlight") }

    for (i, outcome) in outcomes.enumerated() {
        guard let wanted = expect["results"]?[i], let name = wanted["error"]?.stringValue else {
            if case .failure(let error) = outcome { Issue.record("call \(i + 1): \(error)") }
            continue
        }
        guard case .failure(let error as HardcoverError) = outcome else { Issue.record("call \(i + 1) should fail with \(name)"); continue }
        #expect(hardcoverErrorName(error) == name)
        for (field, value) in wanted["fields"]?.objectValue ?? [:] { #expect(reflect(error)[field] == value, "\(field)") }
    }
}
