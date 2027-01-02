import CoreData
import Foundation

/// Returns Stockypoo to a clean starting position.
///
/// Portfolios, the stock catalogue, market data and everything recorded against
/// them are deleted. Tax rules, Bandit Bank rates and the saved API key are
/// configuration rather than data, so they are kept.
struct ClearAllDataService {

    static let clearedEntityNames = [
        "Portfolio", "Holding", "TradeTransaction", "BanditBankEntry", "TaxTransaction",
        "DividendRecord", "PortfolioPerformanceSnapshot", "PortfolioBenchmark",
        "Stock", "DailyPriceBar", "MarketDividendEvent", "StockSplitEvent",
        "StockListingEvent",
        "MarketDataSyncState", "ExchangeRate", "MarketIndex", "IndexPriceBar"
    ]

    static let keptEntityNames = ["SimulationSettings", "TaxYearRules", "TaxBand"]

    private static let clearedDefaultsKeys = [
        "portfolioDisplayOrder",
        "ContentView.lastDailySnapshotUTC",
        "Stockypoo.Debug.GeneratedPerformanceSnapshotIDs",
        "Stockypoo.corporateActions.historyStartDate"
    ]

    private static let clearedDefaultsPrefix = "performanceHistory.rebuilt."

    var defaults: UserDefaults = .standard

    /// Deletes in a single save, so a failure leaves all data in place.
    /// Must be called on the context's queue.
    /// Pass a dedicated context: a failure rolls back all of its pending changes.
    func clearAllData(in context: NSManagedObjectContext) throws {
        do {
            for entityName in Self.clearedEntityNames {
                let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
                request.includesPropertyValues = false
                try context.fetch(request).forEach(context.delete)
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        clearDefaults()
    }

    /// Removes remembered state that refers to the deleted data.
    private func clearDefaults() {
        let rebuiltKeys = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(Self.clearedDefaultsPrefix) }
        (Self.clearedDefaultsKeys + rebuiltKeys).forEach {
            defaults.removeObject(forKey: $0)
        }
    }
}