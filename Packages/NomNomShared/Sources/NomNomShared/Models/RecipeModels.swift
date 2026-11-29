import Foundation

// MARK: - RecipeIngredient

/// Structured ingredient entry inside a saved multi-serving `Recipe`.
public struct RecipeIngredient: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var foodItemId: UUID?
    public var displayName: String
    public var brand: String?
    public var servingLabel: String
    public var quantity: Double
    public var gramWeight: Double?
    public var nutrition: NutritionSnapshot

    public init(
        id: UUID = UUID(),
        foodItemId: UUID? = nil,
        displayName: String,
        brand: String? = nil,
        servingLabel: String,
        quantity: Double = 1.0,
        gramWeight: Double? = nil,
        nutrition: NutritionSnapshot
    ) {
        self.id = id
        self.foodItemId = foodItemId
        self.displayName = displayName
        self.brand = brand
        self.servingLabel = servingLabel
        self.quantity = quantity
        self.gramWeight = gramWeight
        self.nutrition = nutrition
    }

    public init(from item: MealEntryItem) {
        self.id = item.id
        self.foodItemId = item.foodItemId
        self.displayName = item.displayName
        self.brand = item.brand
        self.servingLabel = item.servingLabel
        self.quantity = item.quantity * item.portionMultiplier
        self.gramWeight = item.gramWeight.map { $0 * item.portionMultiplier }
        self.nutrition = item.effectiveNutrition
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case foodItemId = "food_item_id"
        case displayName = "display_name"
        case brand
        case servingLabel = "serving_label"
        case quantity
        case gramWeight = "gram_weight"
        case nutrition
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.foodItemId = try container.decodeIfPresent(UUID.self, forKey: .foodItemId)
        self.displayName = try container.decode(String.self, forKey: .displayName)
        self.brand = try container.decodeIfPresent(String.self, forKey: .brand)
        self.servingLabel = try container.decode(String.self, forKey: .servingLabel)
        self.quantity = try container.decodeIfPresent(Double.self, forKey: .quantity) ?? 1.0
        self.gramWeight = try container.decodeIfPresent(Double.self, forKey: .gramWeight)
        self.nutrition = try container.decode(NutritionSnapshot.self, forKey: .nutrition)
    }

    /// Converts this recipe ingredient into a `MealEntryItem`, scaled by `scale` with a fresh UUID.
    public func toMealEntryItem(
        id: UUID = UUID(),
        mealId: UUID? = nil,
        scale: Double = 1.0
    ) -> MealEntryItem {
        let safeScale = scale.isFinite ? max(0, scale) : 0
        return MealEntryItem(
            id: id,
            mealId: mealId,
            foodItemId: foodItemId,
            displayName: displayName,
            brand: brand,
            servingLabel: servingLabel,
            quantity: quantity * safeScale,
            gramWeight: gramWeight.map { $0 * safeScale },
            portionMultiplier: 1.0,
            confidence: nil,
            nutrition: nutrition.scaled(by: safeScale),
            ingredients: []
        )
    }
}

// MARK: - Recipe

/// Saved multi-serving recipe reusable across meals with automatic per-serving nutrition scaling.
public struct Recipe: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var defaultMealType: MealType
    public var totalServings: Double
    public var notes: String?
    public var photoAssetId: UUID?
    public var items: [MealEntryItem]
    public var syncSeq: Int64?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        defaultMealType: MealType = .lunch,
        totalServings: Double = 1.0,
        notes: String? = nil,
        photoAssetId: UUID? = nil,
        items: [MealEntryItem] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        syncSeq: Int64? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.defaultMealType = defaultMealType
        self.totalServings = totalServings
        self.notes = notes
        self.photoAssetId = photoAssetId
        self.items = items
        self.syncSeq = syncSeq
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    public init(
        id: UUID = UUID(),
        name: String,
        defaultMealType: MealType = .lunch,
        totalServings: Double = 1.0,
        notes: String? = nil,
        photoAssetId: UUID? = nil,
        ingredients: [RecipeIngredient],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        syncSeq: Int64? = nil,
        deletedAt: Date? = nil
    ) {
        self.init(
            id: id,
            name: name,
            defaultMealType: defaultMealType,
            totalServings: totalServings,
            notes: notes,
            photoAssetId: photoAssetId,
            items: ingredients.map { $0.toMealEntryItem(id: $0.id, mealId: nil, scale: 1.0) },
            createdAt: createdAt,
            updatedAt: updatedAt,
            syncSeq: syncSeq,
            deletedAt: deletedAt
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case defaultMealType = "default_meal_type"
        case totalServings = "total_servings"
        case notes
        case photoAssetId = "photo_asset_id"
        case items
        case syncSeq = "sync_seq"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.defaultMealType = try container.decodeIfPresent(MealType.self, forKey: .defaultMealType) ?? .lunch
        self.totalServings = try container.decodeIfPresent(Double.self, forKey: .totalServings) ?? 1.0
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
        self.photoAssetId = try container.decodeIfPresent(UUID.self, forKey: .photoAssetId)
        self.items = try container.decodeIfPresent([MealEntryItem].self, forKey: .items) ?? []
        self.syncSeq = try container.decodeIfPresent(Int64.self, forKey: .syncSeq)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
    }

    /// Convenience tombstone flag.
    public var isDeleted: Bool {
        deletedAt != nil
    }

    /// Flattened ingredient views derived from `items`.
    public var recipeIngredients: [RecipeIngredient] {
        items.map(RecipeIngredient.init(from:))
    }

    /// Safe denominator clamping `totalServings` at `0.25` to prevent division by zero.
    public var effectiveTotalServings: Double {
        let finite = totalServings.isFinite ? totalServings : 1.0
        return max(finite, 0.25)
    }

    /// Combined nutrition for the entire recipe batch.
    public var totalNutrition: NutritionSnapshot {
        NutritionSnapshot.sum(items.map(\.effectiveNutrition))
    }

    /// Nutrition for a single serving (`totalNutrition / max(totalServings, 0.25)`).
    public var nutritionPerServing: NutritionSnapshot {
        totalNutrition.scaled(by: 1.0 / effectiveTotalServings)
    }

    /// Creates scaled `MealEntryItem` records with fresh UUIDs for `servingsEaten` servings of this recipe.
    public func makeMealItems(
        servingsEaten: Double = 1.0,
        mealId: UUID? = nil
    ) -> [MealEntryItem] {
        let safeServings = servingsEaten.isFinite ? max(0, servingsEaten) : 0
        let scale = safeServings / effectiveTotalServings
        return Self.scaleItems(items, by: scale, mealId: mealId)
    }

    /// Creates a loggable `Meal` from this recipe for the requested number of servings.
    public func toMeal(
        servingsEaten: Double = 1.0,
        mealType: MealType? = nil,
        eatenAt: Date = Date(),
        localDate: String,
        timezoneId: String = TimeZone.current.identifier
    ) -> Meal {
        let mealId = UUID()
        let now = Date()
        return Meal(
            id: mealId,
            localDate: localDate,
            eatenAt: eatenAt,
            timezoneId: timezoneId,
            mealType: mealType ?? defaultMealType,
            title: name,
            notes: notes,
            captureMethod: .manualDB,
            aiStatus: .none,
            items: makeMealItems(servingsEaten: servingsEaten, mealId: mealId),
            photoIds: [],
            createdAt: now,
            updatedAt: now
        )
    }

    /// Scales a list of `MealEntryItem`s cleanly by `scale` while regenerating all item & ingredient UUIDs
    /// and preserving exact effective nutrition (including toggleable optional ingredients).
    internal static func scaleItems(
        _ items: [MealEntryItem],
        by scale: Double,
        mealId: UUID?
    ) -> [MealEntryItem] {
        let safeScale = scale.isFinite ? max(0, scale) : 0
        return items.map { item in
            let safePortion = item.portionMultiplier.isFinite ? max(0, item.portionMultiplier) : 1.0
            let baseScale = safePortion * safeScale
            let scaledIngredients = item.ingredients.map { ingredient in
                let ingredientScale = ingredient.isOptionalEstimate ? safeScale : baseScale
                return IngredientEstimate(
                    id: UUID(),
                    name: ingredient.name,
                    category: ingredient.category,
                    estimatedGrams: ingredient.estimatedGrams.map { $0 * ingredientScale },
                    nutrition: ingredient.nutrition.scaled(by: ingredientScale),
                    isOptionalEstimate: ingredient.isOptionalEstimate,
                    isIncluded: ingredient.isIncluded
                )
            }
            return MealEntryItem(
                id: UUID(),
                mealId: mealId,
                foodItemId: item.foodItemId,
                displayName: item.displayName,
                brand: item.brand,
                servingLabel: item.servingLabel,
                quantity: item.quantity * baseScale,
                gramWeight: item.gramWeight.map { $0 * baseScale },
                portionMultiplier: 1.0,
                confidence: item.confidence,
                nutrition: item.nutrition.scaled(by: baseScale),
                ingredients: scaledIngredients
            )
        }
    }
}
