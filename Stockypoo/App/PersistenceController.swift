import CoreData
import Foundation
import OSLog

/// Owns the Core Data stack used by Stockypoo.
final class PersistenceController {

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
        category: "PersistenceController"
    )

    static let shared = PersistenceController()

    /// All persistent containers in the process must use the same model
    /// instance. Loading a fresh model for every in-memory test container
    /// makes Core Data register multiple NSEntityDescriptions for the same
    /// NSManagedObject subclasses, which can make relationship assignments
    /// fail even when both objects have the same Swift class name.
    private static let managedObjectModel: NSManagedObjectModel = {
        guard
            let modelURL = Bundle(for: PersistenceController.self)
                .url(forResource: "Stockypoo", withExtension: "momd"),
            let model = NSManagedObjectModel(contentsOf: modelURL)
        else {
            fatalError("Unable to load the Stockypoo Core Data model.")
        }
        return model
    }()

    let container: NSPersistentContainer

    /// The one-off CGT cash migration. It starts only after the earlier
    /// view-context migrations have finished, because opening balances feed
    /// the realised-gain calculation. Anything else that rewrites snapshots
    /// should await `waitForTaxCashMigration()` first so the two never create
    /// the same daily snapshot from different contexts.
    private var taxCashMigrationTask: Task<Void, Never>?

    func waitForTaxCashMigration() async {
        await taxCashMigrationTask?.value
    }

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(
            name: "Stockypoo",
            managedObjectModel: Self.managedObjectModel
        )

        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
        }

        // Allow existing stores to adopt additive changes through inferred migration.
        container.persistentStoreDescriptions.forEach { description in
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
        }

        container.loadPersistentStores { description, error in
            guard let error = error else {
                if description.type != NSInMemoryStoreType {
                    Self.backfillLegacyOpeningBalanceDates(in: self.container.viewContext, storeURL: description.url)
                    Self.normaliseLegacyDateOnlyFields(in: self.container.viewContext, storeURL: description.url)
                    Self.backfillLegacyOpeningBalanceQuantities(in: self.container.viewContext, storeURL: description.url)
                }
                Self.normaliseStoredExchangeRates(in: self.container.viewContext)
                do {
                    try SimulationRulesSeeder.seedDefaultsIfNeeded(in: self.container.viewContext)
                } catch {
                    fatalError("Unable to seed Stockypoo simulation rules: \(error)")
                }
                if description.type != NSInMemoryStoreType {
                    let container = self.container
                    let storeURL = description.url
                    self.taxCashMigrationTask = Task {
                        // The earlier migrations are queued on the view
                        // context; an empty block queued behind them only
                        // returns once they have all run.
                        await container.viewContext.perform { }
                        let taxMigrationContext = container.newBackgroundContext()
                        taxMigrationContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
                        await Self.backfillCapitalGainsTaxCash(
                            in: taxMigrationContext,
                            storeURL: storeURL
                        )
                    }
                }
                return
            }
            fatalError("Unable to load Stockypoo Core Data store: \(error)")
        }

        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.shouldDeleteInaccessibleFaults = true
        container.viewContext.automaticallyMergesChangesFromParent = true
    }



    /// Backfills opening dates once for holdings created before the field existed.
    /// updatedAt is only an estimate, so each migrated date is flagged for review.
    private static func backfillLegacyOpeningBalanceDates(
        in context: NSManagedObjectContext,
        storeURL: URL?
    ) {
        let storeIdentity = storeURL?.standardizedFileURL.path ?? "default"
        let migrationKey = "Stockypoo.openingBalanceDateBackfill.v1.\(storeIdentity)"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        context.perform {
            let request: NSFetchRequest<Holding> = Holding.fetchRequest()
            request.predicate = NSPredicate(format: "openingBalanceAsOf == nil")

            do {
                let holdings = try context.fetch(request)
                for holding in holdings {
                    guard
                        let portfolio = holding.portfolio,
                        let stock = holding.stock
                    else {
                        continue
                    }

                    let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
                    tradeRequest.predicate = NSPredicate(
                        format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                        portfolio,
                        stock,
                        TransactionStatus.completed.rawValue
                    )

                    // Ledger-backed holdings do not use the opening-balance date.
                    if try context.count(for: tradeRequest) > 0 {
                        holding.needsOpeningBalanceDateReview = false
                        continue
                    }

                    guard Decimal(string: (holding.quantity ?? NSDecimalNumber.zero).stringValue) ?? .zero > .zero else {
                        holding.needsOpeningBalanceDateReview = false
                        continue
                    }

                    if let estimatedDate = holding.updatedAt {
                        holding.openingBalanceDate = estimatedDate
                    }
                    holding.needsOpeningBalanceDateReview = true
                }

                if context.hasChanges {
                    try context.save()
                }

                // Set the marker only after the backfill has been saved successfully.
                UserDefaults.standard.set(true, forKey: migrationKey)
            } catch {
                Self.logger.error("Opening balance date migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Converts date-picker values saved before UTC date-only storage into
    /// stable UTC-midnight dates. This prevents BST/local-time offsets shifting
    /// portfolio inception and manual opening dates by one calendar day.
    private static func normaliseLegacyDateOnlyFields(
        in context: NSManagedObjectContext,
        storeURL: URL?
    ) {
        let storeIdentity = storeURL?.standardizedFileURL.path ?? "default"
        let migrationKey = "Stockypoo.utcDateOnlyNormalisation.v2.\(storeIdentity)"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        context.perform {
            do {
                let portfolioRequest: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
                for portfolio in try context.fetch(portfolioRequest) {
                    if let startDate = portfolio.startDate {
                        portfolio.startDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
                    }
                }

                let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
                for holding in try context.fetch(holdingRequest) {
                    if let openingDate = holding.openingBalanceDate {
                        holding.openingBalanceDate =
                            UTCDateBoundary.localCalendarDayAsUTC(for: openingDate)
                    }
                }

                // Historical purchase dates were previously stored as local
                // date-picker midnights. Convert them once so ex-date comparisons
                // and historical replay use the same UTC calendar-day boundary.
                let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
                for trade in try context.fetch(tradeRequest) {
                    if let executedAt = trade.executedAt {
                        trade.executedAt =
                            UTCDateBoundary.localCalendarDayAsUTC(for: executedAt)
                    }
                    if let marketPriceAsOf = trade.marketPriceAsOf {
                        trade.marketPriceAsOf =
                            UTCDateBoundary.localCalendarDayAsUTC(for: marketPriceAsOf)
                    }
                }

                if context.hasChanges {
                    try context.save()
                }
                UserDefaults.standard.set(true, forKey: migrationKey)
            } catch {
                Self.logger.error("UTC date-only migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Copies legacy manual holdings into immutable opening-balance fields.
    /// Holdings with completed trades are left untouched because their original
    /// opening quantity can no longer be inferred reliably from mutable totals.
    private static func backfillLegacyOpeningBalanceQuantities(
        in context: NSManagedObjectContext,
        storeURL: URL?
    ) {
        let storeIdentity = storeURL?.standardizedFileURL.path ?? "default"
        let migrationKey = "Stockypoo.openingBalanceQuantityBackfill.v1.\(storeIdentity)"
        guard !UserDefaults.standard.bool(forKey: migrationKey) else { return }

        context.perform {
            let request: NSFetchRequest<Holding> = Holding.fetchRequest()
            request.predicate = NSPredicate(format: "openingBalanceQuantity == nil")

            do {
                let holdings = try context.fetch(request)
                for holding in holdings {
                    guard let portfolio = holding.portfolio,
                          let stock = holding.stock else {
                        continue
                    }

                    let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
                    tradeRequest.predicate = NSPredicate(
                        format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                        portfolio,
                        stock,
                        TransactionStatus.completed.rawValue
                    )
                    guard try context.count(for: tradeRequest) == 0 else {
                        continue
                    }

                    holding.openingBalanceQuantityDecimal = (holding.quantity ?? .zero).decimalValue
                    holding.openingBalanceCostBasisGBPDecimal =
                        (holding.totalCostBasisGBP ?? NSDecimalNumber.zero).decimalValue
                }

                if context.hasChanges {
                    try context.save()
                }
                UserDefaults.standard.set(true, forKey: migrationKey)
            } catch {
                Self.logger.error("Opening balance quantity migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Applies CGT to historical sale cash entries once after upgrading to
    /// the net-of-tax cash model. Per-sale amounts make this safe to retry.
    ///
    /// The done-marker lives in the store's own metadata rather than
    /// UserDefaults, so restoring either the store or the defaults on their
    /// own cannot make the migration skip. A repeat run is harmless.
    private static func backfillCapitalGainsTaxCash(
        in context: NSManagedObjectContext,
        storeURL: URL?
    ) async {
        let migrationKey = "Stockypoo.capitalGainsTaxCashBackfill.v2"
        guard let coordinator = context.persistentStoreCoordinator,
              let store = coordinator.persistentStores.first(where: { $0.url == storeURL })
                ?? coordinator.persistentStores.first else { return }
        if coordinator.metadata(for: store)[migrationKey] as? Bool == true { return }

        await context.perform {
            do {
                let salesRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
                salesRequest.predicate = NSPredicate(
                    format: "statusRawValue == %@ AND tradeTypeRawValue == %@",
                    TransactionStatus.completed.rawValue,
                    TradeType.sell.rawValue
                )
                salesRequest.sortDescriptors = [
                    NSSortDescriptor(key: "executedAt", ascending: true)
                ]

                var firstSaleByTaxYear: [String: TradeTransaction] = [:]
                for sale in try context.fetch(salesRequest) {
                    guard let date = sale.executedAt else { continue }
                    let taxYear = Self.ukTaxYearKey(for: date)
                    if firstSaleByTaxYear[taxYear] == nil {
                        firstSaleByTaxYear[taxYear] = sale
                    }
                }

                for sale in firstSaleByTaxYear.values.sorted(by: {
                    ($0.executedAt ?? .distantPast) < ($1.executedAt ?? .distantPast)
                }) {
                    guard let portfolio = sale.portfolio,
                          let stock = sale.stock,
                          let date = sale.executedAt else {
                        continue
                    }

                    let history = try RealisedGainLossService().calculate(
                        for: portfolio,
                        stock: stock,
                        in: context
                    )
                    _ = try RealisedGainLossProcessingService().process(
                        history,
                        for: portfolio,
                        stock: stock,
                        taxYearDate: date,
                        in: context
                    )
                    if context.hasChanges {
                        try context.save()
                    }
                }

                let cashHistory = PortfolioCashHistoryService()
                let portfolioRequest: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
                for portfolio in try context.fetch(portfolioRequest) {
                    try portfolio.refreshTaxPaidTotal(in: context)
                    let cash = try cashHistory.currentCashBalance(
                        for: portfolio,
                        in: context
                    )
                    portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash)
                }

                if context.hasChanges {
                    try context.save()
                }
                // Written to disk with the store's next save. If that never
                // comes the migration simply runs again, which is idempotent.
                var metadata = coordinator.metadata(for: store)
                metadata[migrationKey] = true
                coordinator.setMetadata(metadata, for: store)
            } catch {
                context.rollback()
                Self.logger.error("CGT cash migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func ukTaxYearKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }

    /// Cleans up exchange rates created before currency codes and dates
    /// were normalised on insertion.
    private static func normaliseStoredExchangeRates(in context: NSManagedObjectContext) {
        context.perform {
            let request: NSFetchRequest<ExchangeRate> = ExchangeRate.fetchRequest()
            request.fetchBatchSize = 100

            do {
                let rates = try context.fetch(request)
                var utcCalendar = Calendar(identifier: .gregorian)
                utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

                for rate in rates {
                    rate.baseCurrencyCode = rate.baseCurrencyCode?
                        .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    rate.quoteCurrencyCode = rate.quoteCurrencyCode?
                        .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if let rateDate = rate.rateDate {
                        rate.rateDate = utcCalendar.startOfDay(for: rateDate)
                    }
                }

                // Save only for rates changed here, so this queued block
                // never commits another caller's pending edits on its own.
                if rates.contains(where: { $0.hasPersistentChangedValues }) {
                    try context.save()
                }
            } catch {
                // Lookup also tolerates legacy values if cleanup fails.
                Self.logger.error("ExchangeRate migration failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Saves the view context when it contains changes.
    func save() throws {
        let context = container.viewContext
        guard context.hasChanges else { return }
        try context.save()
    }
}
