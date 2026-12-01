import Foundation

/// Counts a request the way the gateway does: one unit per top-level field,
/// and never less than the minimum. Used only to pace requests, so a small
/// scanner is enough; no GraphQL parser ships in the SDK.
enum RequestCost {
    static func of(_ query: String) -> Int {
        max(fieldCount(query), ClientConstants.minimumCost)
    }

    /// Counted top-level fields, without the per-request minimum.
    static func fieldCount(_ query: String) -> Int {
        var scanner = Scanner(query)
        return scanner.countFields()
    }

    private struct Scanner {
        private let text: [Character]
        private var i = 0

        init(_ query: String) {
            text = Array(Self.withoutNoise(query))
        }

        // Blanks out comments and strings, so their contents can't be mistaken for syntax.
        private static func withoutNoise(_ query: String) -> String {
            let noise = ["\"\"\"[\\s\\S]*?\"\"\"", "\"(?:\\\\.|[^\"\\\\])*\"", "#[^\\n]*"]

            return noise.reduce(query) { text, pattern in
                text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
            }
        }

        mutating func countFields() -> Int {
            skipFragmentDefinitions()
            moveToSelectionSet()

            var braces = 0
            var parens = 0
            var cost = 0
            var previous: Character = " "
            var afterSpread = false

            while i < text.count {
                let character = text[i]

                switch character {
                case "(": parens += 1
                case ")": parens -= 1
                case "{" where parens == 0: braces += 1

                case "}" where parens == 0:
                    braces -= 1
                    if braces == 0 { return cost }

                case _ where braces == 1 && parens == 0 && Self.startsName(character):
                    let name = readName()
                    let isAlias = nextSignificant() == ":"
                    let isDirective = previous == "@"
                    let free = ClientConstants.freeFields.contains(name) && !afterSpread

                    if !isAlias, !isDirective, name != "on", !free { cost += 1 }

                    previous = "a"
                    afterSpread = false
                    continue

                default: break
                }

                if !character.isWhitespace {
                    afterSpread = character == "." && previous == "."
                    previous = character
                }
                i += 1
            }

            return cost
        }

        // The operation is the first thing that isn't a fragment definition.
        private mutating func skipFragmentDefinitions() {
            while true {
                while i < text.count, text[i].isWhitespace { i += 1 }
                guard text[i...].starts(with: Array("fragment")) else { return }
                skipBlock()
            }
        }

        private mutating func skipBlock() {
            while i < text.count, text[i] != "{" { i += 1 }

            var depth = 0
            while i < text.count {
                if text[i] == "{" { depth += 1 }
                if text[i] == "}" { depth -= 1 }
                i += 1
                if depth == 0 { return }
            }
        }

        // Past the name and variable definitions, to the opening brace.
        private mutating func moveToSelectionSet() {
            var parens = 0
            while i < text.count {
                if text[i] == "(" { parens += 1 }
                if text[i] == ")" { parens -= 1 }
                if text[i] == "{", parens == 0 { return }
                i += 1
            }
        }

        private mutating func readName() -> String {
            let start = i
            while i < text.count, Self.startsName(text[i]) || text[i].isNumber { i += 1 }
            return String(text[start..<i])
        }

        private func nextSignificant() -> Character? {
            text[i...].first { !$0.isWhitespace }
        }

        private static func startsName(_ character: Character) -> Bool {
            character == "_" || (character.isASCII && character.isLetter)
        }
    }
}
