public enum ShellWord {
    /// For a command that a person copies: quoted only when it has to be. What the terminal would act on instead of showing it is left out.
    public static func told(_ s: String) -> String {
        let seen = String(String.UnicodeScalarView(s.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }))
        let plain = !seen.isEmpty && seen.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "/._-:,+@%=".utf8.contains($0) }
        return plain ? seen : quoted(seen)
    }

    /// One word for `sh`, whatever is in it. It looks at scalars: for Swift a quote with an accent after it is another Character than a quote,
    /// so `replacing` leaves it, and for the shell the word ends there.
    public static func quoted(_ s: String) -> String {
        "'" + s.unicodeScalars.split(separator: "'", omittingEmptySubsequences: false).map { String($0) }.joined(separator: #"'\''"#) + "'"
    }
}
