import Foundation
import Testing
@testable import Hardcover

// A realistic response shape (camelCase aliases, as the server returns them
// for the Swift documents), decoded into the generated types.
private let bookResponse: JSONValue = [
    "data": [
        "books_by_pk": [
            "id": 328491, "slug": "project-hail-mary", "title": "Project Hail Mary", "subtitle": nil,
            "releaseYear": 2021, "pages": 476, "audioSeconds": 58_200, "rating": 4.52,
            "ratingsCount": 21_000, "usersCount": 60_000,
            "cachedImage": ["id": 1, "url": "https://assets.hardcover.app/cover.jpg", "width": 400, "height": 600, "color": "#1a1a2e"],
            "cachedContributors": [["author": ["id": 204214, "name": "Andy Weir", "slug": "andy-weir"], "contribution": nil, "primary": true]],
            "cachedFeaturedSeries": [:],
            "headline": nil, "description": "A lone astronaut…", "releaseDate": "2021-05-04", "editionsCount": 80,
            "cachedTags": ["Genre": [["tag": "Science Fiction", "tagSlug": "science-fiction", "count": 900]]],
            "cachedHeaderImage": [:],
            "ratingsDistribution": [],
            "contributions": [["contribution": nil, "author": ["id": 204214, "slug": "andy-weir", "name": "Andy Weir", "cachedImage": [:], "booksCount": 12]]],
            "bookSeries": [],
        ],
    ],
]

private func client(serving body: JSONValue) throws -> HardcoverClient {
    var options = HardcoverClient.Options()
    options.transport = MockTransport([["status": 200, "body": body]])
    return try HardcoverClient(token: "hc_pat_test", options: options)
}

@Test func getBookDecodesIntoGeneratedTypes() async throws {
    let book = try #require(try await client(serving: bookResponse).request(TypedOperations.getBook, variables: ["id": 328491]).books_by_pk)
    #expect(book.title == "Project Hail Mary")
    #expect(book.releaseYear == 2021)
    #expect(book.contributions.first?.author?.name == "Andy Weir")
    #expect(book.cachedContributors.first?.primary == true)
    #expect(book.cachedImage.url?.hasSuffix("cover.jpg") == true)
    #expect(book.cachedFeaturedSeries.series == nil) // `{}` decodes as an empty column
    #expect(book.cachedTags["Genre"]?.first?.tag == "Science Fiction")
}

@Test func meDecodesIntoGeneratedTypes() async throws {
    let body: JSONValue = ["data": ["me": [[
        "id": 42, "username": "reader", "name": "Reader", "bio": nil, "flair": nil,
        "cachedImage": [:], "cachedCover": [:], "cachedGenres": [["tag": "Fantasy", "count": 31]],
        "booksCount": 310, "followersCount": 12, "followedUsersCount": 40, "pro": false, "admin": false, "createdAt": "2023-01-01T00:00:00Z",
        "accountPrivacySettingId": 1, "activityPrivacySettingsId": 1,
    ]]]]
    let me = try #require(try await client(serving: body).request(TypedOperations.me).me.first)
    #expect(me.username == "reader")
    #expect(me.cachedGenres.first?.tag == "Fantasy")
}

@Test func missingNonNullFieldIsADecodeError() async throws {
    // The shared resource fixtures are this sparse; strict types refuse them.
    let body: JSONValue = ["data": ["books_by_pk": ["id": 7, "title": "Book 7"]]]
    await #expect(throws: HardcoverError.self) {
        try await client(serving: body).request(TypedOperations.getBook, variables: ["id": 7])
    }
}
