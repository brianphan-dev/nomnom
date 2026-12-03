import Testing
@testable import NomNomShared

@Suite("ServingQueryParser")
struct ServingQueryParserTests {
    // MARK: - parseNumericInput

    @Test("Parses decimals, integers, European comma decimals, and optional x/× suffixes")
    func parseNumericDecimalsAndMultipliers() {
        #expect(ServingQueryParser.parseNumericInput("0.5") == 0.5)
        #expect(ServingQueryParser.parseNumericInput(".5") == 0.5)
        #expect(ServingQueryParser.parseNumericInput(".75") == 0.75)
        #expect(ServingQueryParser.parseNumericInput("1.25") == 1.25)
        #expect(ServingQueryParser.parseNumericInput("2,5") == 2.5)
        #expect(ServingQueryParser.parseNumericInput(",5") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("0.33") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("2") == 2.0)
        #expect(ServingQueryParser.parseNumericInput("  1.5  ") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("0.5x") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("0.5X") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1.5×") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("2 x") == 2.0)
        #expect(ServingQueryParser.parseNumericInput("0.5 ×") == 0.5)
    }

    @Test("Parses simple and mixed slash fractions with 2-decimal rounding")
    func parseNumericSlashFractions() {
        #expect(ServingQueryParser.parseNumericInput("1/2") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1/3") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("2/3") == 0.67)
        #expect(ServingQueryParser.parseNumericInput("1/4") == 0.25)
        #expect(ServingQueryParser.parseNumericInput("3/4") == 0.75)
        #expect(ServingQueryParser.parseNumericInput("1/8") == 0.13)
        #expect(ServingQueryParser.parseNumericInput("3/2") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("1 1/2") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("2 1/4") == 2.25)
        #expect(ServingQueryParser.parseNumericInput("1-1/2") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("1 / 2") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1⁄2") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1/2x") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1 1/2×") == 1.5)
    }

    @Test("Parses standalone and mixed Unicode vulgar fractions")
    func parseNumericUnicodeFractions() {
        #expect(ServingQueryParser.parseNumericInput("½") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("¼") == 0.25)
        #expect(ServingQueryParser.parseNumericInput("¾") == 0.75)
        #expect(ServingQueryParser.parseNumericInput("⅓") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("⅔") == 0.67)
        #expect(ServingQueryParser.parseNumericInput("⅛") == 0.13)
        #expect(ServingQueryParser.parseNumericInput("1½") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("1 ½") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("2¼") == 2.25)
        #expect(ServingQueryParser.parseNumericInput("1-½") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("½x") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("1½×") == 1.5)
    }

    @Test("Parses common English quantity words case-insensitively including six")
    func parseNumericEnglishWords() {
        #expect(ServingQueryParser.parseNumericInput("half") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("a half") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("one half") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("one-half") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("quarter") == 0.25)
        #expect(ServingQueryParser.parseNumericInput("a quarter") == 0.25)
        #expect(ServingQueryParser.parseNumericInput("one quarter") == 0.25)
        #expect(ServingQueryParser.parseNumericInput("third") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("a third") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("one third") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("two thirds") == 0.67)
        #expect(ServingQueryParser.parseNumericInput("three quarters") == 0.75)
        #expect(ServingQueryParser.parseNumericInput("one") == 1.0)
        #expect(ServingQueryParser.parseNumericInput("two") == 2.0)
        #expect(ServingQueryParser.parseNumericInput("three") == 3.0)
        #expect(ServingQueryParser.parseNumericInput("four") == 4.0)
        #expect(ServingQueryParser.parseNumericInput("five") == 5.0)
        #expect(ServingQueryParser.parseNumericInput("six") == 6.0)
        #expect(ServingQueryParser.parseNumericInput("couple") == 2.0)
        #expect(ServingQueryParser.parseNumericInput("a couple") == 2.0)
        #expect(ServingQueryParser.parseNumericInput("  HALF  ") == 0.5)
        #expect(ServingQueryParser.parseNumericInput("Three Quarters") == 0.75)
        #expect(ServingQueryParser.parseNumericInput("one and a half") == 1.5)
        #expect(ServingQueryParser.parseNumericInput("2 and 1/2") == 2.5)
    }

    @Test("Enforces validQuantityRange bounds and rejects invalid, zero, negative, NaN/Inf, and division-by-zero inputs")
    func parseNumericBoundsAndRejections() {
        // Inclusive range boundaries
        #expect(ServingQueryParser.parseNumericInput("0.05") == 0.05)
        #expect(ServingQueryParser.parseNumericInput("1/20") == 0.05)
        #expect(ServingQueryParser.parseNumericInput("50") == 50.0)
        #expect(ServingQueryParser.parseNumericInput("50.0") == 50.0)
        #expect(ServingQueryParser.parseNumericInput("100/2") == 50.0)

        // Rounding check
        #expect(ServingQueryParser.parseNumericInput("0.334") == 0.33)
        #expect(ServingQueryParser.parseNumericInput("0.335") == 0.34)

        // Out of range
        #expect(ServingQueryParser.parseNumericInput("0") == nil)
        #expect(ServingQueryParser.parseNumericInput("0.0") == nil)
        #expect(ServingQueryParser.parseNumericInput("0.04") == nil)
        #expect(ServingQueryParser.parseNumericInput("0.049") == nil)
        #expect(ServingQueryParser.parseNumericInput("1/21") == nil)
        #expect(ServingQueryParser.parseNumericInput("50.01") == nil)
        #expect(ServingQueryParser.parseNumericInput("51") == nil)
        #expect(ServingQueryParser.parseNumericInput("100") == nil)

        // Negatives, non-finite, division by zero, malformed
        #expect(ServingQueryParser.parseNumericInput("") == nil)
        #expect(ServingQueryParser.parseNumericInput("   ") == nil)
        #expect(ServingQueryParser.parseNumericInput("-0.5") == nil)
        #expect(ServingQueryParser.parseNumericInput("-1/2") == nil)
        #expect(ServingQueryParser.parseNumericInput("1/-2") == nil)
        #expect(ServingQueryParser.parseNumericInput("+1") == nil)
        #expect(ServingQueryParser.parseNumericInput("NaN") == nil)
        #expect(ServingQueryParser.parseNumericInput("nan") == nil)
        #expect(ServingQueryParser.parseNumericInput("Infinity") == nil)
        #expect(ServingQueryParser.parseNumericInput("inf") == nil)
        #expect(ServingQueryParser.parseNumericInput("1/0") == nil)
        #expect(ServingQueryParser.parseNumericInput("0/2") == nil)
        #expect(ServingQueryParser.parseNumericInput("1 0/2") == nil)
        #expect(ServingQueryParser.parseNumericInput("1 1/0") == nil)
        #expect(ServingQueryParser.parseNumericInput("1/2/3") == nil)
        #expect(ServingQueryParser.parseNumericInput("1 - 1/2") == nil)
        #expect(ServingQueryParser.parseNumericInput("0.5xx") == nil)
        #expect(ServingQueryParser.parseNumericInput("x") == nil)
        #expect(ServingQueryParser.parseNumericInput("×") == nil)
        #expect(ServingQueryParser.parseNumericInput("1.") == nil)
        #expect(ServingQueryParser.parseNumericInput(".") == nil)
        #expect(ServingQueryParser.parseNumericInput("1.2.3") == nil)
        #expect(ServingQueryParser.parseNumericInput("2%") == nil)
        #expect(ServingQueryParser.parseNumericInput("1e2") == nil)
        #expect(ServingQueryParser.parseNumericInput("0x10") == nil)
        #expect(ServingQueryParser.parseNumericInput("half and half") == nil)
        #expect(ServingQueryParser.parseNumericInput("avocado") == nil)
    }

    // MARK: - parse(_:) — Natural Language & Fraction Queries

    @Test("Extracts half phrases and strips leading articles/prepositions while preserving food casing")
    func parseHalfPhrasesAndArticles() {
        #expect(ServingQueryParser.parse("half avocado") == ParsedServingQuery(searchQuery: "avocado", quantity: 0.5))
        #expect(ServingQueryParser.parse("half an avocado") == ParsedServingQuery(searchQuery: "avocado", quantity: 0.5))
        #expect(ServingQueryParser.parse("half a bagel") == ParsedServingQuery(searchQuery: "bagel", quantity: 0.5))
        #expect(ServingQueryParser.parse("half of a burrito") == ParsedServingQuery(searchQuery: "burrito", quantity: 0.5))
        #expect(ServingQueryParser.parse("half of an avocado") == ParsedServingQuery(searchQuery: "avocado", quantity: 0.5))
        #expect(ServingQueryParser.parse("half the pizza") == ParsedServingQuery(searchQuery: "pizza", quantity: 0.5))
        #expect(ServingQueryParser.parse("half of the pizza") == ParsedServingQuery(searchQuery: "pizza", quantity: 0.5))
        #expect(ServingQueryParser.parse("a half banana") == ParsedServingQuery(searchQuery: "banana", quantity: 0.5))
        #expect(ServingQueryParser.parse("one half chicken breast") == ParsedServingQuery(searchQuery: "chicken breast", quantity: 0.5))
        #expect(ServingQueryParser.parse("  Half   Chicken Breast  ") == ParsedServingQuery(searchQuery: "Chicken Breast", quantity: 0.5))
    }

    @Test("Extracts quarters, thirds, three quarters, Unicode fractions, and mixed fractions")
    func parseFractionsAndUnicodeInQueries() {
        #expect(ServingQueryParser.parse("quarter pizza") == ParsedServingQuery(searchQuery: "pizza", quantity: 0.25))
        #expect(ServingQueryParser.parse("1/4 of a cake") == ParsedServingQuery(searchQuery: "cake", quantity: 0.25))
        #expect(ServingQueryParser.parse("a quarter cup oats") == ParsedServingQuery(searchQuery: "cup oats", quantity: 0.25))
        #expect(ServingQueryParser.parse("a third of a baguette") == ParsedServingQuery(searchQuery: "baguette", quantity: 0.33))
        #expect(ServingQueryParser.parse("1/3 cup rice") == ParsedServingQuery(searchQuery: "cup rice", quantity: 0.33))
        #expect(ServingQueryParser.parse("two thirds cup yogurt") == ParsedServingQuery(searchQuery: "cup yogurt", quantity: 0.67))
        #expect(ServingQueryParser.parse("three quarters of a sandwich") == ParsedServingQuery(searchQuery: "sandwich", quantity: 0.75))
        #expect(ServingQueryParser.parse("3/4 cup yogurt") == ParsedServingQuery(searchQuery: "cup yogurt", quantity: 0.75))
        #expect(ServingQueryParser.parse("½ bagel") == ParsedServingQuery(searchQuery: "bagel", quantity: 0.5))
        #expect(ServingQueryParser.parse("½ banana") == ParsedServingQuery(searchQuery: "banana", quantity: 0.5))
        #expect(ServingQueryParser.parse("1½ scoops whey") == ParsedServingQuery(searchQuery: "scoops whey", quantity: 1.5))
        #expect(ServingQueryParser.parse("1 ½ scoops whey") == ParsedServingQuery(searchQuery: "scoops whey", quantity: 1.5))
        #expect(ServingQueryParser.parse("1 1/2 chicken breast") == ParsedServingQuery(searchQuery: "chicken breast", quantity: 1.5))
        #expect(ServingQueryParser.parse("1-1/2 chicken breast") == ParsedServingQuery(searchQuery: "chicken breast", quantity: 1.5))
        #expect(ServingQueryParser.parse("2 1/4 cups rice") == ParsedServingQuery(searchQuery: "cups rice", quantity: 2.25))
        #expect(ServingQueryParser.parse("one and a half bagels") == ParsedServingQuery(searchQuery: "bagels", quantity: 1.5))
    }

    @Test("Extracts decimals, multiplier suffixes, integers, and English count words")
    func parseDecimalsMultipliersAndWholeWords() {
        #expect(ServingQueryParser.parse("0.5x rice") == ParsedServingQuery(searchQuery: "rice", quantity: 0.5))
        #expect(ServingQueryParser.parse("0.5× rice") == ParsedServingQuery(searchQuery: "rice", quantity: 0.5))
        #expect(ServingQueryParser.parse("0.5 rice") == ParsedServingQuery(searchQuery: "rice", quantity: 0.5))
        #expect(ServingQueryParser.parse(".5 avocado") == ParsedServingQuery(searchQuery: "avocado", quantity: 0.5))
        #expect(ServingQueryParser.parse("1.5 chicken breast") == ParsedServingQuery(searchQuery: "chicken breast", quantity: 1.5))
        #expect(ServingQueryParser.parse("2,5 rice") == ParsedServingQuery(searchQuery: "rice", quantity: 2.5))
        #expect(ServingQueryParser.parse("2x eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("2 x eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("2 eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("two eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("six chicken nuggets") == ParsedServingQuery(searchQuery: "chicken nuggets", quantity: 6.0))
        #expect(ServingQueryParser.parse("a couple eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("a couple of eggs") == ParsedServingQuery(searchQuery: "eggs", quantity: 2.0))
        #expect(ServingQueryParser.parse("couple of bananas") == ParsedServingQuery(searchQuery: "bananas", quantity: 2.0))
    }

    @Test("Strips optional serving(s) of and portion(s) of phrases cleanly")
    func parseServingAndPortionConnectors() {
        #expect(ServingQueryParser.parse("half a serving of whey") == ParsedServingQuery(searchQuery: "whey", quantity: 0.5))
        #expect(ServingQueryParser.parse("half serving of whey") == ParsedServingQuery(searchQuery: "whey", quantity: 0.5))
        #expect(ServingQueryParser.parse("half of a serving of whey") == ParsedServingQuery(searchQuery: "whey", quantity: 0.5))
        #expect(ServingQueryParser.parse("a half serving of whey") == ParsedServingQuery(searchQuery: "whey", quantity: 0.5))
        #expect(ServingQueryParser.parse("1/2 serving of protein powder") == ParsedServingQuery(searchQuery: "protein powder", quantity: 0.5))
        #expect(ServingQueryParser.parse("2 servings of oatmeal") == ParsedServingQuery(searchQuery: "oatmeal", quantity: 2.0))
        #expect(ServingQueryParser.parse("1.5 portions of rice") == ParsedServingQuery(searchQuery: "rice", quantity: 1.5))
        #expect(ServingQueryParser.parse("half a portion of the pasta") == ParsedServingQuery(searchQuery: "pasta", quantity: 0.5))
        #expect(ServingQueryParser.parse("2 servings of a protein shake") == ParsedServingQuery(searchQuery: "protein shake", quantity: 2.0))
    }

    // MARK: - parse(_:) — Critical Safety Guards

    @Test("Never strips percentages from dairy, bread, or chocolate names")
    func guardPercentages() {
        #expect(ServingQueryParser.parse("2% milk") == ParsedServingQuery(searchQuery: "2% milk", quantity: nil))
        #expect(ServingQueryParser.parse("1% cottage cheese") == ParsedServingQuery(searchQuery: "1% cottage cheese", quantity: nil))
        #expect(ServingQueryParser.parse("0% greek yogurt") == ParsedServingQuery(searchQuery: "0% greek yogurt", quantity: nil))
        #expect(ServingQueryParser.parse("100% whole wheat bread") == ParsedServingQuery(searchQuery: "100% whole wheat bread", quantity: nil))
        #expect(ServingQueryParser.parse("2 % milk") == ParsedServingQuery(searchQuery: "2 % milk", quantity: nil))
        #expect(ServingQueryParser.parse("2 percent milk") == ParsedServingQuery(searchQuery: "2 percent milk", quantity: nil))
        #expect(ServingQueryParser.parse("85% dark chocolate") == ParsedServingQuery(searchQuery: "85% dark chocolate", quantity: nil))

        // Explicit leading quantity before a percentage food still works
        #expect(ServingQueryParser.parse("half 2% milk") == ParsedServingQuery(searchQuery: "2% milk", quantity: 0.5))
        #expect(ServingQueryParser.parse("2 1% milk") == ParsedServingQuery(searchQuery: "1% milk", quantity: 2.0))
    }

    @Test("Never strips numbers glued to brand/food names, weight suffixes, lean/fat ratios, or half-and-half")
    func guardGluedNumbersAndFoodPhrases() {
        #expect(ServingQueryParser.parse("7up") == ParsedServingQuery(searchQuery: "7up", quantity: nil))
        #expect(ServingQueryParser.parse("5-spice chicken") == ParsedServingQuery(searchQuery: "5-spice chicken", quantity: nil))
        #expect(ServingQueryParser.parse("a1 sauce") == ParsedServingQuery(searchQuery: "a1 sauce", quantity: nil))
        #expect(ServingQueryParser.parse("3-cheese pasta") == ParsedServingQuery(searchQuery: "3-cheese pasta", quantity: nil))
        #expect(ServingQueryParser.parse("100g chicken") == ParsedServingQuery(searchQuery: "100g chicken", quantity: nil))
        #expect(ServingQueryParser.parse("12oz steak") == ParsedServingQuery(searchQuery: "12oz steak", quantity: nil))
        #expect(ServingQueryParser.parse("0.5xrice") == ParsedServingQuery(searchQuery: "0.5xrice", quantity: nil))
        #expect(ServingQueryParser.parse("1/2bagel") == ParsedServingQuery(searchQuery: "1/2bagel", quantity: nil))
        #expect(ServingQueryParser.parse("2-3 eggs") == ParsedServingQuery(searchQuery: "2-3 eggs", quantity: nil))
        #expect(ServingQueryParser.parse("100 calorie pack") == ParsedServingQuery(searchQuery: "100 calorie pack", quantity: nil))
        #expect(ServingQueryParser.parse("1000 island dressing") == ParsedServingQuery(searchQuery: "1000 island dressing", quantity: nil))

        // Lean/fat ratios and half-and-half creamer
        #expect(ServingQueryParser.parse("93/7 ground beef") == ParsedServingQuery(searchQuery: "93/7 ground beef", quantity: nil))
        #expect(ServingQueryParser.parse("85/15 ground beef") == ParsedServingQuery(searchQuery: "85/15 ground beef", quantity: nil))
        #expect(ServingQueryParser.parse("80/20 ground beef") == ParsedServingQuery(searchQuery: "80/20 ground beef", quantity: nil))
        #expect(ServingQueryParser.parse("50/50 spring mix") == ParsedServingQuery(searchQuery: "50/50 spring mix", quantity: nil))
        #expect(ServingQueryParser.parse("half and half") == ParsedServingQuery(searchQuery: "half and half", quantity: nil))
        #expect(ServingQueryParser.parse("half & half") == ParsedServingQuery(searchQuery: "half & half", quantity: nil))

        // Explicit leading quantities before those foods still work
        #expect(ServingQueryParser.parse("2 93/7 ground beef") == ParsedServingQuery(searchQuery: "93/7 ground beef", quantity: 2.0))
        #expect(ServingQueryParser.parse("1/2 cup half and half") == ParsedServingQuery(searchQuery: "cup half and half", quantity: 0.5))
    }

    @Test("Never returns an empty searchQuery for bare quantities, dangling connectors, or out-of-range numbers")
    func guardBareQuantitiesAndEmptyRemainders() {
        #expect(ServingQueryParser.parse("") == ParsedServingQuery(searchQuery: "", quantity: nil))
        #expect(ServingQueryParser.parse("   ") == ParsedServingQuery(searchQuery: "", quantity: nil))
        #expect(ServingQueryParser.parse("half") == ParsedServingQuery(searchQuery: "half", quantity: nil))
        #expect(ServingQueryParser.parse("2") == ParsedServingQuery(searchQuery: "2", quantity: nil))
        #expect(ServingQueryParser.parse("0.5") == ParsedServingQuery(searchQuery: "0.5", quantity: nil))
        #expect(ServingQueryParser.parse("0.5x") == ParsedServingQuery(searchQuery: "0.5x", quantity: nil))
        #expect(ServingQueryParser.parse("1/2") == ParsedServingQuery(searchQuery: "1/2", quantity: nil))
        #expect(ServingQueryParser.parse("1 1/2") == ParsedServingQuery(searchQuery: "1 1/2", quantity: nil))
        #expect(ServingQueryParser.parse("½") == ParsedServingQuery(searchQuery: "½", quantity: nil))
        #expect(ServingQueryParser.parse("three quarters") == ParsedServingQuery(searchQuery: "three quarters", quantity: nil))
        #expect(ServingQueryParser.parse("one half") == ParsedServingQuery(searchQuery: "one half", quantity: nil))

        // Dangling connectors must not collapse to empty or split the multi-word quantity
        #expect(ServingQueryParser.parse("half a") == ParsedServingQuery(searchQuery: "half a", quantity: nil))
        #expect(ServingQueryParser.parse("half of a") == ParsedServingQuery(searchQuery: "half of a", quantity: nil))
        #expect(ServingQueryParser.parse("half a serving of") == ParsedServingQuery(searchQuery: "half a serving of", quantity: nil))
        #expect(ServingQueryParser.parse("one half of a") == ParsedServingQuery(searchQuery: "one half of a", quantity: nil))
        #expect(ServingQueryParser.parse("1 1/2 of a") == ParsedServingQuery(searchQuery: "1 1/2 of a", quantity: nil))
        #expect(ServingQueryParser.parse("three quarters of a") == ParsedServingQuery(searchQuery: "three quarters of a", quantity: nil))

        // Invalid or out-of-range leading quantities must not partially split
        #expect(ServingQueryParser.parse("1 1/0 chicken") == ParsedServingQuery(searchQuery: "1 1/0 chicken", quantity: nil))
        #expect(ServingQueryParser.parse("50 1/2 chicken") == ParsedServingQuery(searchQuery: "50 1/2 chicken", quantity: nil))
        #expect(ServingQueryParser.parse("50 ½ chicken") == ParsedServingQuery(searchQuery: "50 ½ chicken", quantity: nil))
        #expect(ServingQueryParser.parse("0 eggs") == ParsedServingQuery(searchQuery: "0 eggs", quantity: nil))
        #expect(ServingQueryParser.parse("51 grapes") == ParsedServingQuery(searchQuery: "51 grapes", quantity: nil))
        #expect(ServingQueryParser.parse("50 grapes") == ParsedServingQuery(searchQuery: "grapes", quantity: 50.0))

        // Plain food queries remain untouched
        #expect(ServingQueryParser.parse("avocado") == ParsedServingQuery(searchQuery: "avocado", quantity: nil))
        #expect(ServingQueryParser.parse("a bagel") == ParsedServingQuery(searchQuery: "a bagel", quantity: nil))
        #expect(ServingQueryParser.parse("grilled chicken breast") == ParsedServingQuery(searchQuery: "grilled chicken breast", quantity: nil))
    }
}
