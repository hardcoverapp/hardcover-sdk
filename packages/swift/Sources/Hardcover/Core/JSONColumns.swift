// The one JSON column type that isn't generated: the ratings distribution,
// sorted lowest first as it's decoded. The rest (CachedImage, RatingCount, …)
// are generated from shared/json-shapes.json into Generated/JSONShapes.swift.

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
