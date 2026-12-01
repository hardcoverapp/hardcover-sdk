// Reads who you are, then one book with its authors and series.
// Run: HARDCOVER_API_KEY=hc_pat_… swift run QuickStart [bookId]
// HARDCOVER_ENV (prod, staging, local) or HARDCOVER_API_URL picks the API.
import Foundation
import Hardcover

let env = ProcessInfo.processInfo.environment
var options = HardcoverClient.Options()
options.environment = ["staging": .staging, "local": .local][env["HARDCOVER_ENV"] ?? ""] ?? .prod
options.endpoint = env["HARDCOVER_API_URL"].flatMap(URL.init(string:))
let client = try HardcoverClient(token: env["HARDCOVER_API_KEY"], options: options)

guard let me = try await client.request(TypedOperations.me).me.first else {
    fatalError("No user for this token")
}
print("Signed in as @\(me.username ?? "?") · \(me.booksCount) books · \(me.followersCount) followers")

let bookId = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 328491
guard let book = try await client.request(TypedOperations.getBook, variables: ["id": .number(Double(bookId))]).books_by_pk else {
    fatalError("No book \(bookId)")
}

print("\n\(book.title ?? "Untitled") (\(book.releaseYear.map(String.init) ?? "n.d."))")
print("by", book.contributions.compactMap { $0.author?.name }.joined(separator: ", "))
for entry in book.bookSeries {
    print("series:", entry.series?.name ?? "?", entry.position.map { "#\($0)" } ?? "")
}
print("rating \(book.rating.map { String(format: "%.2f", $0) } ?? "-") from \(book.ratingsCount) ratings")
print("cover:", book.cachedImage.url ?? "none")
if let genres = book.cachedTags["Genre"] {
    print("genres:", genres.prefix(4).compactMap(\.tag).joined(separator: ", "))
}
