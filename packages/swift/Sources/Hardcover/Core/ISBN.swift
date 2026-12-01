/// An ISBN as the API compares it: no spaces or hyphens, uppercase. It isn't
/// validated; exact lookups don't need that.
func cleanISBN(_ code: String) -> String {
    code.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
}
