import Foundation
import Hardcover
import Testing

// Live tests hit a real API and read the same variables as the TypeScript ones:
//   HARDCOVER_LIVE=1        turns them on (a token alone never does)
//   HARDCOVER_API_KEY       a personal access token
//   HARDCOVER_ENV           local (default here), staging or prod
//   HARDCOVER_API_URL       overrides the endpoint
// Run with `pnpm test:live`. Reads only so far.
enum Live {
    private static let env = ProcessInfo.processInfo.environment

    static let enabled = env["HARDCOVER_LIVE"] == "1" && env["HARDCOVER_API_KEY"]?.isEmpty == false

    /// One client for the whole run, so its pacing sees every request the token makes.
    static let client: HardcoverClient = {
        var options = HardcoverClient.Options()
        options.environment = ["staging": .staging, "prod": .prod][env["HARDCOVER_ENV"] ?? ""] ?? .local
        options.endpoint = env["HARDCOVER_API_URL"].flatMap(URL.init(string:))
        options.userAgent = "hardcover-sdk-live-tests"
        return try! HardcoverClient(token: env["HARDCOVER_API_KEY"], options: options)
    }()
}
