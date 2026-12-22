import Foundation

/// Provider values and manual overrides for one catalogue stock.
/// A manual value wins field by field; a provider refresh never touches it.
struct StockClassification: Equatable {
    /// Common sector choices for consistent manual classification.
    static let standardSectors = [
        "Technology",
        "Telecommunications",
        "Healthcare",
        "Financials",
        "Real Estate",
        "Consumer Discretionary",
        "Consumer Staples",
        "Industrials",
        "Basic Materials",
        "Energy",
        "Utilities"
    ]

    var providerSector: String?
    var providerIndustry: String?
    var manualSector: String?
    var manualIndustry: String?

    var sector: String? { Self.cleaned(manualSector) ?? Self.cleaned(providerSector) }
    var industry: String? { Self.cleaned(manualIndustry) ?? Self.cleaned(providerIndustry) }

    var hasManualOverride: Bool {
        Self.cleaned(manualSector) != nil || Self.cleaned(manualIndustry) != nil
    }

    /// Trims a value and treats blanks and export null markers as missing.
    static func cleaned(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != "\\N", text.lowercased() != "null" else { return nil }
        return text
    }
}

/// The classification part of a provider's company profile.
struct CompanyProfileClassification: Equatable {
    let sector: String?
    let industry: String?
    /// When the provider says its row last changed.
    let providerUpdatedAt: Date?
}

/// One entry in a provider's company profile catalogue.
struct CompanyProfileSeries: Decodable, Equatable {
    let symbol: String
    let name: String?
    let country: String?
}

struct CompanyProfileCatalogue: Decodable {
    let series: [CompanyProfileSeries]
}

/// A source of company profiles.
protocol CompanyProfileProvider {
    var identifier: String { get }

    /// Returns nil when the provider has no profile it can safely match.
    func fetchCompanyProfile(
        symbol: String,
        countryCode: String,
        companyName: String
    ) async throws -> CompanyProfileClassification?
}

extension Stock {
    var classification: StockClassification {
        StockClassification(
            providerSector: providerSector,
            providerIndustry: providerIndustry,
            manualSector: manualSector,
            manualIndustry: manualIndustry
        )
    }
}
