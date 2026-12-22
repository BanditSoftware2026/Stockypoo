import Foundation

/// Canonical sectors used for manual stock classification suggestions.
enum StockClassificationSector: String, CaseIterable, Identifiable {
    case technology = "Technology"
    case telecommunications = "Telecommunications"
    case healthcare = "Healthcare"
    case financials = "Financials"
    case realEstate = "Real Estate"
    case consumerDiscretionary = "Consumer Discretionary"
    case consumerStaples = "Consumer Staples"
    case industrials = "Industrials"
    case basicMaterials = "Basic Materials"
    case energy = "Energy"
    case utilities = "Utilities"

    var id: String { rawValue }

    /// Standard industry suggestions belonging to this sector.
    var industries: [String] {
        switch self {
        case .technology:
            return ["Technology"]
        case .telecommunications:
            return ["Telecommunications"]
        case .healthcare:
            return ["Health Care"]
        case .financials:
            return ["Banks", "Financial Services", "Insurance"]
        case .realEstate:
            return ["Real Estate"]
        case .consumerDiscretionary:
            return [
                "Automobiles and Parts",
                "Consumer Products and Services",
                "Media",
                "Retail",
                "Travel and Leisure"
            ]
        case .consumerStaples:
            return [
                "Food, Beverage and Tobacco",
                "Personal Care",
                "Drug and Grocery Stores"
            ]
        case .industrials:
            return ["Construction and Materials", "Industrial Goods and Services"]
        case .basicMaterials:
            return ["Basic Resources", "Chemicals"]
        case .energy:
            return ["Energy"]
        case .utilities:
            return ["Utilities"]
        }
    }

    /// Resolves a stored or provider sector value to its canonical sector.
    static func matching(_ value: String?) -> Self? {
        guard let cleanedValue = StockClassification.cleaned(value) else { return nil }
        return allCases.first { $0.rawValue.caseInsensitiveCompare(cleanedValue) == .orderedSame }
    }
}
