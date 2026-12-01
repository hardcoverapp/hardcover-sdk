// Types for JSON columns the schema only knows as `jsonb` (spec/03, Types for
// JSON columns). Mirrors packages/typescript/src/core/json-columns.ts.
//
// The shapes are observed from the API, not guaranteed: names here are
// camelCase whatever the stored key, an empty column arrives as `{}`, and the server can add or
// drop keys at any time. That's why every field is optional.

/// A cover, author photo or avatar. `{}` when there's no image.
public struct CachedImage: Codable, Sendable, Hashable {
    public var id: Int?
    public var url: String?
    public var width: Int?
    public var height: Int?
    /// Dominant color as a hex string, e.g. "#ddd8d7".
    public var color: String?
    public var colorName: String?

    // Stored in snake_case, unlike the rest of the API's fields.
    enum CodingKeys: String, CodingKey {
        case id
        case url
        case width
        case height
        case color
        case colorName = "color_name"
    }
}

/// The person behind a credit.
public struct CachedAuthor: Codable, Sendable, Hashable {
    public var id: Int?
    public var slug: String?
    public var name: String?
    public var image: CachedImage?
}

/// One credited person on a book or edition.
public struct CachedContributor: Codable, Sendable, Hashable {
    public var author: CachedAuthor?
    /// "Author", "Narrator", "Illustrator", …
    public var contribution: String?
    /// The credit the site shows first.
    public var primary: Bool?
    public var contributorRoleId: Int?
    public var contributorRoleName: String?
    public var contributorRoleBlurb: String?
    public var contributorSpecializationId: Int?
    public var contributorSpecializationName: String?
    public var contributorSpecializationBlurb: String?

    // Stored in snake_case, unlike the rest of the API's fields.
    enum CodingKeys: String, CodingKey {
        case author
        case contribution
        case primary
        case contributorRoleId = "contributor_role_id"
        case contributorRoleName = "contributor_role_name"
        case contributorRoleBlurb = "contributor_role_blurb"
        case contributorSpecializationId = "contributor_specialization_id"
        case contributorSpecializationName = "contributor_specialization_name"
        case contributorSpecializationBlurb = "contributor_specialization_blurb"
    }
}

/// A tag with how many readers applied it. Unlike the others, these keys are stored in camelCase.
public struct CachedTag: Codable, Sendable, Hashable {
    public var tag: String?
    public var tagSlug: String?
    public var category: String?
    public var categorySlug: String?
    public var count: Int?
    public var spoilerRatio: Double?
}

/// Tags grouped by category: "Genre", "Mood", "Tag", "Content Warning", …
public typealias CachedTags = [String: [CachedTag]]

/// One of a reader's most-read genres, counted from the books they've read.
public struct CachedGenre: Codable, Sendable, Hashable {
    public var tag: String?
    public var tagSlug: String?
    /// How many of the reader's read books have this genre.
    public var count: Int?
}

/// A series, as the featured-series column describes it.
public struct CachedSeries: Codable, Sendable, Hashable {
    public var id: Int?
    public var name: String?
    public var slug: String?
    public var booksCount: Int?
    public var primaryBooksCount: Int?

    // Stored in snake_case, unlike the rest of the API's fields.
    enum CodingKeys: String, CodingKey {
        case id
        case name
        case slug
        case booksCount = "books_count"
        case primaryBooksCount = "primary_books_count"
    }
}

/// The series the site features for a book, e.g. "Red Rising Saga" #1. `{}` when it has none.
public struct CachedFeaturedSeries: Codable, Sendable, Hashable {
    public var id: Int?
    public var series: CachedSeries?
    /// The book's number in the series.
    public var position: Double?
    /// The position as written, e.g. "1" or "1-3".
    public var details: String?
    public var featured: Bool?
    public var collection: Bool?
    public var unreleased: Bool?
}

/// How many ratings a book has at one star value (half stars included).
public struct RatingCount: Codable, Sendable, Hashable {
    public var rating: Double
    public var count: Int
}

/// A book's ratings at each star value someone gave, lowest first (the site
/// stores them in no order). Fill in the missing steps with zero for a histogram.
public struct RatingsDistribution: RandomAccessCollection, Codable, Sendable, Hashable {
    private let counts: [RatingCount]

    public init(_ counts: [RatingCount]) {
        self.counts = counts.sorted { $0.rating < $1.rating }
    }

    public init(from decoder: any Decoder) throws {
        self.init(try [RatingCount](from: decoder))
    }

    public func encode(to encoder: any Encoder) throws { try counts.encode(to: encoder) }

    public var startIndex: Int { counts.startIndex }
    public var endIndex: Int { counts.endIndex }
    public subscript(position: Int) -> RatingCount { counts[position] }
}
