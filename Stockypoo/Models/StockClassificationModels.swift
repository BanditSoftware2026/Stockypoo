import Foundation

/// Provider values and manual overrides for one catalogue stock.
/// A manual value wins field by field; a provider refresh never touches it.
struct StockClassification: Equatable {
    /// Canonical sector choices for consistent manual classification.
    static var standardSectors: [String] {
        StockClassificationSector.allCases.map(\.rawValue)
    }

    /// Returns standard industry choices for a sector, or an empty list when unknown.
    static func standardIndustries(for sector: String?) -> [String] {
        StockClassificationSector.matching(sector)?.industries ?? []
    }

    var providerSector: String?
    var providerIndustry: String?
    var manualSector: String?
    var manualIndustry: String?

    /// A manual sector wins. Otherwise the provider's sector is used, mapped
    /// to a canonical sector where the two taxonomies differ. The stored
    /// provider value itself is never changed.
    var sector: String? {
        Self.cleaned(manualSector)
            ?? Self.canonicalSector(forProviderSector: providerSector, industry: providerIndustry)
    }

    /// The provider calls telecoms "Communication Services", a wider group that
    /// also holds media and internet companies, so only telecom industries map.
    static func canonicalSector(forProviderSector sector: String?, industry: String?) -> String? {
        guard let sector = cleaned(sector) else { return nil }
        if sector.caseInsensitiveCompare("Communication Services") == .orderedSame,
           cleaned(industry)?.localizedCaseInsensitiveContains("telecom") == true {
            return StockClassificationSector.telecommunications.rawValue
        }
        return sector
    }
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

/// Classification and instrument identity from a provider's company profile.
struct CompanyProfileClassification: Equatable {
    let sector: String?
    let industry: String?
    let beta: Double?
    /// When the provider says its row last changed.
    let providerUpdatedAt: Date?
    /// The country the provider lists for the company.
    var countryCode: String? = nil
    /// Instrument type identified by the provider's ETF/fund flags.
    var assetType: AssetType? = nil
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
        companyName: String,
        marketCode: String?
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
