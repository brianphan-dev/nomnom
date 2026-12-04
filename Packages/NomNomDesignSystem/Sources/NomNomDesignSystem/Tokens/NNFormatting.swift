import Foundation

/// Copy and numeral formatting helpers adhering strictly to nomnom Content Fundamentals:
/// - Digits with thousands separators (`1,118`), units lowercase with a space (`612 kcal`, `14 g`)
/// - Tight macro lines omit spaces inside unit suffixes (`62/120g`, `P38 C58 F24`)
/// - Multipliers use the typographic multiplication sign `×` (`1.5×`)
/// - Metadata joined by middle dot ` · ` (`Lunch · 12:40`)
/// - Calm neutral over-target copy (`"140 over"`, `"320 left"`), zero exclamation marks, zero emoji
public enum NNFormatting {
    /// Formats a calorie value with thousands separators, rounded to the nearest whole number (e.g. `"1,118"`).
    public static func kcal(_ value: Double) -> String {
        kcal(Int(value.rounded()))
    }

    /// Formats an integer calorie value with thousands separators (e.g. `"1,118"`).
    public static func kcal(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }

    /// Formats a calorie value with the lowercase unit separated by a space (e.g. `"612 kcal"`).
    public static func kcalWithUnit(_ value: Double) -> String {
        "\(kcal(value)) kcal"
    }

    /// Formats grams with a lowercase unit and space (e.g. `"14 g"`).
    public static func grams(_ value: Double) -> String {
        grams(Int(value.rounded()))
    }

    /// Formats integer grams with a lowercase unit and space (e.g. `"14 g"`).
    public static func grams(_ value: Int) -> String {
        "\(kcal(value)) g"
    }

    /// Formats tight macro bar values (e.g. `"62/120g"` when target is given, or `"62g"`).
    public static func gramsCompact(_ value: Double, target: Double? = nil) -> String {
        let roundedValue = Int(value.rounded())
        if let target, target > 0 {
            return "\(roundedValue)/\(Int(target.rounded()))g"
        }
        return "\(roundedValue)g"
    }

    /// Formats a portion multiplier using the typographic multiplication sign `×` (e.g. `"1.5×"`, `"1×"`, `"0.75×"`).
    public static func multiplier(_ value: Double) -> String {
        "\(compactDecimal(value))\u{00D7}"
    }

    /// Parses a user-entered portion number, supporting decimals (`.` or `,`), optional trailing `x`/`×`,
    /// simple and mixed fractions (`"1/2"`, `"1 1/2"`), and Unicode fractions (`"½"`, `"1½"`).
    ///
    /// Returns `nil` for `<= 0`, non-finite values, division by zero, or non-numeric strings.
    public static func parsePortionNumber(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let last = text.last, last == "x" || last == "X" || last == "\u{00D7}" {
            text.removeLast()
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return nil }

        // Unicode vulgar fractions (standalone e.g. "½" or mixed e.g. "1½", "2 ¼")
        if let last = text.last, let fractionValue = unicodeFractions[last] {
            let prefix = text.dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.isEmpty {
                return fractionValue
            }
            guard let whole = parseWholeDigits(prefix) else { return nil }
            let total = whole + fractionValue
            return (total.isFinite && total > 0) ? total : nil
        }

        // Normalize Unicode fraction / division slashes to ASCII "/"
        let normalizedSlashes = text
            .replacingOccurrences(of: "\u{2044}", with: "/")
            .replacingOccurrences(of: "\u{2215}", with: "/")

        // Simple or mixed slash fractions (e.g. "1/2", "3/4", "1 1/2")
        if normalizedSlashes.contains("/") {
            let parts = normalizedSlashes.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }

            let leftPart = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let rightPart = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !leftPart.isEmpty, !rightPart.isEmpty else { return nil }

            guard let denominator = parseStrictDecimal(rightPart), denominator > 0 else {
                return nil
            }

            let leftTokens = leftPart.split(whereSeparator: \.isWhitespace)
            let total: Double
            if leftTokens.count == 1 {
                guard let numerator = parseStrictDecimal(String(leftTokens[0])), numerator > 0 else {
                    return nil
                }
                total = numerator / denominator
            } else if leftTokens.count == 2 {
                guard let whole = parseWholeDigits(String(leftTokens[0])),
                      let numerator = parseStrictDecimal(String(leftTokens[1])),
                      numerator > 0
                else {
                    return nil
                }
                total = whole + (numerator / denominator)
            } else {
                return nil
            }

            return (total.isFinite && total > 0) ? total : nil
        }

        // Plain decimal with "." or ","
        guard let parsed = parseStrictDecimal(normalizedSlashes), parsed.isFinite, parsed > 0 else {
            return nil
        }
        return parsed
    }

    internal static func compactDecimal(_ value: Double) -> String {
        let safe = value.isFinite ? value : 0
        let scaled = (safe * 100.0).rounded()
        if abs(scaled) < 1e15 {
            let hundredths = Int(scaled)
            if hundredths % 100 == 0 {
                return String(hundredths / 100)
            }
            let rounded = Double(hundredths) / 100.0
            if hundredths % 10 == 0 {
                return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), rounded)
            }
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), rounded)
        }
        return String(format: "%.0f", locale: Locale(identifier: "en_US_POSIX"), safe)
    }

    private static let unicodeFractions: [Character: Double] = [
        "\u{00BC}": 1.0 / 4.0,  // ¼
        "\u{00BD}": 1.0 / 2.0,  // ½
        "\u{00BE}": 3.0 / 4.0,  // ¾
        "\u{2150}": 1.0 / 7.0,  // ⅐
        "\u{2151}": 1.0 / 9.0,  // ⅑
        "\u{2152}": 1.0 / 10.0, // ⅒
        "\u{2153}": 1.0 / 3.0,  // ⅓
        "\u{2154}": 2.0 / 3.0,  // ⅔
        "\u{2155}": 1.0 / 5.0,  // ⅕
        "\u{2156}": 2.0 / 5.0,  // ⅖
        "\u{2157}": 3.0 / 5.0,  // ⅗
        "\u{2158}": 4.0 / 5.0,  // ⅘
        "\u{2159}": 1.0 / 6.0,  // ⅙
        "\u{215A}": 5.0 / 6.0,  // ⅚
        "\u{215B}": 1.0 / 8.0,  // ⅛
        "\u{215C}": 3.0 / 8.0,  // ⅜
        "\u{215D}": 5.0 / 8.0,  // ⅝
        "\u{215E}": 7.0 / 8.0,  // ⅞
    ]

    private static func parseWholeDigits(_ raw: String) -> Double? {
        guard !raw.isEmpty,
              raw.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let value = Double(raw),
              value.isFinite
        else {
            return nil
        }
        return value
    }

    private static func parseStrictDecimal(_ raw: String) -> Double? {
        guard !raw.isEmpty else { return nil }
        var normalized = ""
        normalized.reserveCapacity(raw.count)
        var seenSeparator = false
        var digitCount = 0

        for scalar in raw.unicodeScalars {
            if scalar >= "0" && scalar <= "9" {
                digitCount += 1
                normalized.unicodeScalars.append(scalar)
            } else if scalar == "." || scalar == "," {
                if seenSeparator {
                    return nil
                }
                seenSeparator = true
                normalized.append(".")
            } else {
                return nil
            }
        }

        guard digitCount > 0, let value = Double(normalized), value.isFinite else {
            return nil
        }
        return value
    }

    /// Splits remaining/over-target copy into its formatted numeral and calm suffix (`" left"` or `" over"`).
    public static func remainingParts(consumed: Double, target: Double) -> (amount: String, suffix: String) {
        let difference = target - consumed
        let rounded = Int(abs(difference).rounded())
        let isRemaining = difference >= 0 || rounded == 0
        return (kcal(rounded), isRemaining ? " left" : " over")
    }

    /// Formats calm remaining or over-target copy (`"320 left"` or `"140 over"`). Never scolding, never red.
    public static func remainingText(consumed: Double, target: Double) -> String {
        let parts = remainingParts(consumed: consumed, target: target)
        return parts.amount + parts.suffix
    }

    /// Formats compact inline macro summary (`"P38 C58 F24"`).
    public static func macroCompact(p: Double, c: Double, f: Double) -> String {
        "P\(Int(p.rounded())) C\(Int(c.rounded())) F\(Int(f.rounded()))"
    }

    /// Formats compact inline macro summary with optional values (`"P– C– F–"` for missing values).
    public static func macroCompact(p: Double?, c: Double?, f: Double?) -> String {
        let fmt: (Double?) -> String = { value in
            guard let value else { return "–" }
            return String(Int(value.rounded()))
        }
        return "P\(fmt(p)) C\(fmt(c)) F\(fmt(f))"
    }

    /// Joins non-empty metadata items with the middle dot separator ` · ` (e.g. `"Lunch · 12:40"`).
    public static func metadataLine(_ parts: [String?]) -> String {
        parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " \u{00B7} ")
    }

    /// Variadic convenience overload joining non-empty metadata items with ` · `.
    public static func metadataLine(_ parts: String?...) -> String {
        metadataLine(parts)
    }

    /// Formats the primary save CTA label carrying the live total (`"Save 697 kcal to diary"`).
    public static func saveButtonTitle(kcal value: Double, verb: String = "Save") -> String {
        "\(verb) \(kcal(value)) kcal to diary"
    }

    /// Formats the collapsed sauces/oils/seasonings summary (`"3 · +122"`).
    public static func extrasSummary(count: Int, addedKcal: Double) -> String {
        "\(count) \u{00B7} +\(kcal(addedKcal))"
    }

    /// Formats the offline sync pill copy (`"Offline · 2 queued"` or `"Offline · Queued"`).
    public static func syncOfflineLabel(queued: Int?) -> String {
        if let queued, queued > 0 {
            return "Offline \u{00B7} \(queued) queued"
        }
        return "Offline \u{00B7} Queued"
    }
}
