import Foundation
import CoreData

/// Writes Stock Catalogue classifications.
@MainActor
struct StockClassificationService {
    let context: NSManagedObjectContext

    /// Stores the provider's values. Missing values keep what was stored before
    /// and manual overrides are never changed.
    /// Returns false when the provider has no sector, industry, beta or instrument type.
    @discardableResult
    func refresh(
        _ stock: Stock,
        using provider: CompanyProfileProvider,
        now: Date = Date()
    ) async throws -> Bool {
        // Commodities and crypto are not companies, so there is no profile to match.
        guard ![.commodity, .crypto].contains(stock.assetType) else { return false }
        let profile = try await provider.fetchCompanyProfile(
            symbol: stock.symbol ?? "",
            countryCode: stock.countryCode ?? "",
            companyName: stock.companyName ?? "",
            marketCode: stock.marketCode
        )
        guard let profile,
              profile.sector != nil || profile.industry != nil || profile.beta != nil
                || profile.assetType != nil else {
            // Record the completed lookup even when no usable profile exists.
            // This prevents every visit to the detail screen from repeating it.
            stock.classificationProvider = provider.identifier
            stock.providerClassificationFetchedAt = now
            try save()
            return false
        }

        if let assetType = profile.assetType { stock.assetType = assetType }
        if let sector = profile.sector { stock.providerSector = sector }
        if let industry = profile.industry { stock.providerIndustry = industry }
        // Fill a missing country (European shares have none) as a simplified
        // source-country proxy. A country already stored is never replaced.
        if (stock.countryCode ?? "").isEmpty, let country = profile.countryCode {
            stock.countryCode = country
        }

        if let beta = profile.beta {
            stock.providerBeta = NSNumber(value: beta)
        }
        stock.classificationProvider = provider.identifier
        stock.providerClassificationUpdatedAt = profile.providerUpdatedAt
        stock.providerClassificationFetchedAt = now
        try save()
        return true
    }

    /// A blank value removes that override, so the provider value applies again.
    func saveManual(
        sector: String,
        industry: String,
        for stock: Stock,
        now: Date = Date()
    ) throws {
        stock.manualSector = StockClassification.cleaned(sector)
        stock.manualIndustry = StockClassification.cleaned(industry)
        stock.manualClassificationUpdatedAt = now
        try save()
    }

    private func save() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
