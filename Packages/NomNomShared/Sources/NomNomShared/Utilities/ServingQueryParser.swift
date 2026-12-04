import Foundation

/// Result of parsing a food search query that may begin with a serving quantity expression.
public struct ParsedServingQuery: Sendable, Equatable {
    /// Cleaned food search term with any recognized leading quantity phrase removed.
    public let searchQuery: String
    /// Extracted serving multiplier rounded to at most 2 decimal places, or `nil` when none was found.
    public let quantity: Double?

    public init(searchQuery: String, quantity: Double?) {
        self.searchQuery = searchQuery
        self.quantity = quantity
    }
}

/// Parses serving quantities from standalone numeric/fraction inputs and natural-language food search queries.
///
/// Examples:
/// - `parse("half an avocado")` → `ParsedServingQuery(searchQuery: "avocado", quantity: 0.5)`
/// - `parse("1 1/2 chicken breast")` → `ParsedServingQuery(searchQuery: "chicken breast", quantity: 1.5)`
/// - `parse("2% milk")` → `ParsedServingQuery(searchQuery: "2% milk", quantity: nil)`
/// - `parseNumericInput("1/3")` → `0.33`
public enum ServingQueryParser: Sendable {
    /// Allowed inclusive serving quantity range (`0.05` through `50.0`).
    public static let validQuantityRange: ClosedRange<Double> = 0.05...50.0

    private static let unicodeVulgarFractions: [Character: Double] = [
        "½": 1.0 / 2.0,
        "¼": 1.0 / 4.0,
        "¾": 3.0 / 4.0,
        "⅓": 1.0 / 3.0,
        "⅔": 2.0 / 3.0,
        "⅕": 1.0 / 5.0,
        "⅖": 2.0 / 5.0,
        "⅗": 3.0 / 5.0,
        "⅘": 4.0 / 5.0,
        "⅙": 1.0 / 6.0,
        "⅚": 5.0 / 6.0,
        "⅛": 1.0 / 8.0,
        "⅜": 3.0 / 8.0,
        "⅝": 5.0 / 8.0,
        "⅞": 7.0 / 8.0,
        "⅐": 1.0 / 7.0,
        "⅑": 1.0 / 9.0,
        "⅒": 1.0 / 10.0,
    ]

    private static let englishFractionWords: [String: Double] = [
        "half": 0.5,
        "a half": 0.5,
        "one half": 0.5,
        "one-half": 0.5,
        "quarter": 0.25,
        "a quarter": 0.25,
        "one quarter": 0.25,
        "one-quarter": 0.25,
        "fourth": 0.25,
        "a fourth": 0.25,
        "one fourth": 0.25,
        "one-fourth": 0.25,
        "third": 1.0 / 3.0,
        "a third": 1.0 / 3.0,
        "one third": 1.0 / 3.0,
        "one-third": 1.0 / 3.0,
        "two thirds": 2.0 / 3.0,
        "two-thirds": 2.0 / 3.0,
        "three quarters": 0.75,
        "three-quarters": 0.75,
        "three fourths": 0.75,
        "three-fourths": 0.75,
    ]

    private static let englishWholeWords: [String: Double] = [
        "one": 1.0,
        "two": 2.0,
        "three": 3.0,
        "four": 4.0,
        "five": 5.0,
        "six": 6.0,
    ]

    private static let englishQuantityWords: [String: Double] = {
        var combined = englishFractionWords
        for (word, value) in englishWholeWords {
            combined[word] = value
        }
        combined["couple"] = 2.0
        combined["a couple"] = 2.0
        return combined
    }()

    private static let leadingArticles: Set<String> = ["a", "an", "the"]
    private static let servingUnitWords: Set<String> = ["serving", "servings", "portion", "portions"]
    private static let blockedFollowingTokens: Set<String> = [
        "percent", "pct", "/", "⁄", "and", "&", "n", "'n'",
    ]

    private struct Token {
        let raw: Substring
        let lowercased: String
        let start: String.Index
        let end: String.Index
    }

    // MARK: - Public API

    /// Parses a standalone numeric, fraction, Unicode fraction, or English quantity expression.
    ///
    /// Returns `nil` for empty, malformed, non-positive, non-finite, division-by-zero, or out-of-range
    /// values (outside `validQuantityRange`). Valid values are rounded to at most 2 decimal places.
    public static func parseNumericInput(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleaned = stripOptionalTrailingMultiplier(trimmed)
        guard !cleaned.isEmpty else { return nil }

        if let value = parseStrictDecimal(cleaned) {
            return finalizeQuantity(value)
        }
        if let value = parseUnicodeFraction(cleaned) {
            return finalizeQuantity(value)
        }
        if let value = parseSlashFraction(cleaned) {
            return finalizeQuantity(value)
        }
        if let value = parseWordQuantity(cleaned) {
            return finalizeQuantity(value)
        }
        return nil
    }

    /// Extracts an optional leading serving quantity and cleaned food search term from a search query.
    ///
    /// Preserves percentages (e.g. `"2% milk"`), glued brand/product numbers (e.g. `"7up"`, `"5-spice chicken"`),
    /// lean/fat ratios (e.g. `"93/7 ground beef"`), dairy phrases (e.g. `"half and half"`), and bare quantity
    /// inputs (e.g. `"half"`, `"2"`) by returning `quantity: nil` with the trimmed original query.
    public static func parse(_ raw: String) -> ParsedServingQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedServingQuery(searchQuery: "", quantity: nil)
        }

        // Bare numeric/quantity inputs without any food name must never return an empty searchQuery.
        if parseNumericInput(trimmed) != nil {
            return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
        }

        let tokens = tokenize(trimmed)
        guard tokens.count >= 2 else {
            return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
        }

        let maxPrefixTokens = min(5, tokens.count - 1)
        for prefixCount in stride(from: maxPrefixTokens, through: 1, by: -1) {
            let prefixEnd = tokens[prefixCount - 1].end
            let candidate = String(trimmed[tokens[0].start..<prefixEnd])

            if isLeanFatRatio(candidate) {
                return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
            }
            guard let quantity = parseNumericInput(candidate) else { continue }

            // Once the longest leading quantity phrase matches, validate it rather than
            // splitting it into a shorter sub-prefix (e.g. `"one half of a"` must not fall
            // back to `"one"` + `"half of a"`).
            let nextToken = tokens[prefixCount]
            if shouldBlockFollowingToken(nextToken) {
                return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
            }

            let remainderStartIndex = stripConnectors(from: tokens, startingAt: prefixCount)
            guard remainderStartIndex < tokens.count else {
                return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
            }

            let remainder = String(trimmed[tokens[remainderStartIndex].start...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty, remainder.contains(where: \.isLetter) else {
                return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
            }

            return ParsedServingQuery(searchQuery: remainder, quantity: quantity)
        }

        return ParsedServingQuery(searchQuery: trimmed, quantity: nil)
    }

    // MARK: - Numeric / Fraction Parsing Helpers

    private static func finalizeQuantity(_ value: Double) -> Double? {
        guard value.isFinite, validQuantityRange.contains(value) else {
            return nil
        }
        let rounded = (value * 100).rounded() / 100
        guard rounded.isFinite, validQuantityRange.contains(rounded) else {
            return nil
        }
        return rounded
    }

    /// Strips at most one trailing multiplier suffix (`x`, `X`, or `×`) when preceded
    /// (ignoring intervening whitespace) by an ASCII digit or Unicode vulgar fraction.
    /// This preserves words ending in `x` such as `"six"` and rejects doubled suffixes like `"0.5xx"`.
    private static func stripOptionalTrailingMultiplier(_ text: String) -> String {
        guard let last = text.last, last == "x" || last == "X" || last == "×" else {
            return text
        }
        let beforeSuffix = text.dropLast()
        let trimmedBefore = beforeSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let preceding = trimmedBefore.last,
              isASCIIDigit(preceding) || unicodeVulgarFractions[preceding] != nil else {
            return text
        }
        return trimmedBefore
    }

    /// Parses unsigned decimal values with `.` or `,` (e.g. `"2"`, `"0.5"`, `".5"`, `"1.25"`, `"2,5"`).
    /// Rejects signs, scientific notation, hex literals, NaN/Inf, and trailing-only separators.
    private static func parseStrictDecimal(_ text: String) -> Double? {
        guard !text.isEmpty else { return nil }

        var separatorCount = 0
        var digitsBeforeSeparator = 0
        var digitsAfterSeparator = 0

        for character in text {
            if isASCIIDigit(character) {
                if separatorCount == 0 {
                    digitsBeforeSeparator += 1
                } else {
                    digitsAfterSeparator += 1
                }
            } else if character == "." || character == "," {
                separatorCount += 1
                if separatorCount > 1 {
                    return nil
                }
            } else {
                return nil
            }
        }

        if separatorCount == 0 {
            guard digitsBeforeSeparator > 0 else { return nil }
        } else {
            // Require at least one fractional digit (`".5"` or `"0.5"`), rejecting `"."` and `"1."`.
            guard digitsAfterSeparator > 0 else { return nil }
        }

        let normalized = text.replacingOccurrences(of: ",", with: ".")
        return Double(normalized)
    }

    /// Parses standalone (`"½"`, `"⅛"`) or mixed (`"1½"`, `"1 ½"`, `"2-¼"`) Unicode vulgar fractions.
    private static func parseUnicodeFraction(_ text: String) -> Double? {
        guard let last = text.last, let fractionValue = unicodeVulgarFractions[last] else {
            return nil
        }

        let prefix = text.dropLast()
        if prefix.isEmpty {
            return fractionValue
        }

        let wholePart: Substring
        if prefix.last == "-" {
            // Support `"1-½"` with no spaces around the hyphen; reject `"-½"` or `"1 - ½"`.
            let withoutHyphen = prefix.dropLast()
            guard !withoutHyphen.isEmpty, withoutHyphen.allSatisfy(isASCIIDigit) else {
                return nil
            }
            wholePart = withoutHyphen
        } else {
            let trimmedPrefix = trimTrailingWhitespace(prefix)
            guard !trimmedPrefix.isEmpty, trimmedPrefix.allSatisfy(isASCIIDigit) else {
                return nil
            }
            wholePart = trimmedPrefix
        }

        guard let whole = Double(wholePart) else { return nil }
        return whole + fractionValue
    }

    /// Parses simple (`"1/2"`, `"3/2"`) and mixed (`"1 1/2"`, `"2 1/4"`, `"1-1/2"`) slash fractions.
    private static func parseSlashFraction(_ text: String) -> Double? {
        guard let parts = splitSlashFraction(text) else { return nil }
        return parts.whole + (parts.numerator / parts.denominator)
    }

    private struct SlashFractionParts {
        let whole: Double
        let numerator: Double
        let denominator: Double
        let hasWholePart: Bool
    }

    private static func splitSlashFraction(_ text: String) -> SlashFractionParts? {
        var slashIndex: String.Index?
        for index in text.indices {
            let char = text[index]
            if char == "/" || char == "⁄" {
                if slashIndex != nil {
                    return nil // More than one slash
                }
                slashIndex = index
            }
        }
        guard let slashIndex else { return nil }

        let leftRaw = trimTrailingWhitespace(text[..<slashIndex])
        let rightRaw = trimLeadingWhitespace(text[text.index(after: slashIndex)...])

        guard !leftRaw.isEmpty, !rightRaw.isEmpty, rightRaw.allSatisfy(isASCIIDigit) else {
            return nil
        }
        guard let denominator = Double(rightRaw), denominator > 0 else {
            return nil
        }

        // Case 1: Simple fraction (`"1/2"`, `"3/2"`).
        if leftRaw.allSatisfy(isASCIIDigit) {
            guard let numerator = Double(leftRaw), numerator > 0 else { return nil }
            return SlashFractionParts(
                whole: 0,
                numerator: numerator,
                denominator: denominator,
                hasWholePart: false
            )
        }

        // Case 2: Mixed fraction separated by whitespace (`"1 1/2"`, `"2  1/4"`).
        // Require a proper fractional component (`0 < numerator < denominator`) so
        // queries like `"2 93/7 ground beef"` are not misread as `2 + 93/7`.
        if leftRaw.contains(where: \.isWhitespace) {
            let pieces = leftRaw.split(whereSeparator: \.isWhitespace)
            guard pieces.count == 2,
                  pieces[0].allSatisfy(isASCIIDigit),
                  pieces[1].allSatisfy(isASCIIDigit),
                  let whole = Double(pieces[0]),
                  let numerator = Double(pieces[1]),
                  numerator > 0,
                  numerator < denominator else {
                return nil
            }
            return SlashFractionParts(
                whole: whole,
                numerator: numerator,
                denominator: denominator,
                hasWholePart: true
            )
        }

        // Case 3: Mixed fraction separated by a single hyphen (`"1-1/2"`).
        let hyphenPieces = leftRaw.split(separator: "-", omittingEmptySubsequences: false)
        guard hyphenPieces.count == 2,
              !hyphenPieces[0].isEmpty,
              !hyphenPieces[1].isEmpty,
              hyphenPieces[0].allSatisfy(isASCIIDigit),
              hyphenPieces[1].allSatisfy(isASCIIDigit),
              let whole = Double(hyphenPieces[0]),
              let numerator = Double(hyphenPieces[1]),
              numerator > 0,
              numerator < denominator else {
            return nil
        }
        return SlashFractionParts(
            whole: whole,
            numerator: numerator,
            denominator: denominator,
            hasWholePart: true
        )
    }

    /// Parses common English quantity words and compound `"<whole> and <fraction>"` phrases.
    private static func parseWordQuantity(_ text: String) -> Double? {
        let normalized = text
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        if let direct = englishQuantityWords[normalized] {
            return direct
        }

        // Support natural compound phrases like `"one and a half"`, `"2 and a quarter"`, `"1 and 1/2"`.
        if let andRange = normalized.range(of: " and ") {
            let wholeSegment = String(normalized[..<andRange.lowerBound])
            let fractionSegment = String(normalized[andRange.upperBound...])

            guard let whole = parseWholeNumber(wholeSegment), whole >= 1 else {
                return nil
            }
            guard let fraction = parseProperFraction(fractionSegment) else {
                return nil
            }
            return whole + fraction
        }

        return nil
    }

    private static func parseWholeNumber(_ text: String) -> Double? {
        if let wordValue = englishWholeWords[text] {
            return wordValue
        }
        if !text.isEmpty, text.allSatisfy(isASCIIDigit) {
            return Double(text)
        }
        return nil
    }

    private static func parseProperFraction(_ text: String) -> Double? {
        if let wordFraction = englishFractionWords[text] {
            return wordFraction
        }
        if text.count == 1, let first = text.first, let unicodeFraction = unicodeVulgarFractions[first] {
            return unicodeFraction
        }
        if let slash = splitSlashFraction(text), !slash.hasWholePart {
            let ratio = slash.numerator / slash.denominator
            if ratio > 0 && ratio < 1.0 {
                return ratio
            }
        }
        return nil
    }

    // MARK: - Query Tokenization & Safety Guards

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var index = text.startIndex

        while index < text.endIndex {
            while index < text.endIndex && text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }

            let start = index
            while index < text.endIndex && !text[index].isWhitespace {
                index = text.index(after: index)
            }
            let raw = text[start..<index]
            tokens.append(
                Token(
                    raw: raw,
                    lowercased: raw.lowercased(),
                    start: start,
                    end: index
                )
            )
        }

        return tokens
    }

    /// Guards against common lean/fat or blend ratios like `"93/7"`, `"85/15"`, `"80/20"`, or `"50/50"`.
    private static func isLeanFatRatio(_ candidate: String) -> Bool {
        let cleaned = stripOptionalTrailingMultiplier(candidate)
        // If the user explicitly wrote a multiplier suffix (e.g. `"50/50x"`), treat as a multiplier.
        guard cleaned == candidate,
              let parts = splitSlashFraction(cleaned),
              !parts.hasWholePart else {
            return false
        }
        let sum = parts.numerator + parts.denominator
        return abs(sum - 100.0) < 1e-9 && parts.numerator >= 50.0
    }

    private static func shouldBlockFollowingToken(_ token: Token) -> Bool {
        if token.lowercased.hasPrefix("%") {
            return true
        }
        if blockedFollowingTokens.contains(token.lowercased) {
            return true
        }
        if token.raw.count == 1, let char = token.raw.first, unicodeVulgarFractions[char] != nil {
            return true
        }
        if isRawSlashFractionToken(token.raw), !isLeanFatRatio(String(token.raw)) {
            return true
        }
        return false
    }

    private static func isRawSlashFractionToken(_ token: Substring) -> Bool {
        var slashIndex: Substring.Index?
        for index in token.indices {
            let char = token[index]
            if char == "/" || char == "⁄" {
                if slashIndex != nil { return false }
                slashIndex = index
            }
        }
        guard let slashIndex else { return false }
        let left = token[..<slashIndex]
        let right = token[token.index(after: slashIndex)...]
        return !left.isEmpty && !right.isEmpty
            && left.allSatisfy(isASCIIDigit)
            && right.allSatisfy(isASCIIDigit)
    }

    /// Strips optional leading connectors (`"of"`, articles `"a"`/`"an"`/`"the"`, and
    /// `"serving(s) of"` / `"portion(s) of"`) immediately after a matched quantity phrase.
    private static func stripConnectors(from tokens: [Token], startingAt startIndex: Int) -> Int {
        var index = startIndex

        if index < tokens.count && tokens[index].lowercased == "of" {
            index += 1
        }
        if index < tokens.count && leadingArticles.contains(tokens[index].lowercased) {
            index += 1
        }
        if index + 1 < tokens.count,
           servingUnitWords.contains(tokens[index].lowercased),
           tokens[index + 1].lowercased == "of" {
            index += 2
            if index < tokens.count && leadingArticles.contains(tokens[index].lowercased) {
                index += 1
            }
        }

        return index
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        return scalar.value >= 48 && scalar.value <= 57
    }

    private static func trimLeadingWhitespace(_ substring: Substring) -> Substring {
        var start = substring.startIndex
        while start < substring.endIndex && substring[start].isWhitespace {
            start = substring.index(after: start)
        }
        return substring[start..<substring.endIndex]
    }

    private static func trimTrailingWhitespace(_ substring: Substring) -> Substring {
        var end = substring.endIndex
        while end > substring.startIndex {
            let prev = substring.index(before: end)
            if substring[prev].isWhitespace {
                end = prev
            } else {
                break
            }
        }
        return substring[substring.startIndex..<end]
    }
}
