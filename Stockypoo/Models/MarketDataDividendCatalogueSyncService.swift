import Foundation
import CoreData
import OSLog

private let dividendCatalogueLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
    category: "DividendCatalogueSync"
)

struct MarketDataDividendCatalogueSyncItemResult {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let syncSummary: MarketDataDividendSyncSummary?
    let failureMessage: String?
    let isDeferred: Bool

    var succeeded: Bool { syncSummary != nil }
}

struct MarketDataDividendCatalogueSyncSummary {
    let results: [MarketDataDividendCatalogueSyncItemResult]
    let pendingCount: Int
    let paymentsProcessedCount: Int
    let paymentsFailedCount: Int
    let noEntitlementCount: Int
    let missingPaymentDateCount: Int
    let futurePaymentDateCount: Int
    let nonCashEventCount: Int
    let beforePortfolioStartCount: Int
    let noEntitlementDetails: [String]
    let paymentsDeferred: Bool
    let paymentProcessingError: String?

    var totalCount: Int { results.filter { !$0.isDeferred }.count + pendingCount }
    var succeededCount: Int { results.filter { $0.succeeded }.count }
    var failedCount: Int { results.filter { !$0.succeeded && !$0.isDeferred }.count }
    var insertedOrUpdatedCount: Int {
        results.reduce(0) {
            $0 + (($1.syncSummary?.imported.insertedCount ?? 0)
                + ($1.syncSummary?.imported.updatedCount ?? 0))
        }
    }

    var downloadedEventCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.downloadedEventCount ?? 0) }
    }

    var symbolsWithNoEvents: [String] {
        results.compactMap {
            guard let summary = $0.syncSummary,
                  summary.requestedRangeCount > 0,
                  summary.downloadedEventCount == 0 else { return nil }
            return $0.symbol
        }
    }
    var deletedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.deletedCount ?? 0) }
    }
    var updatedCount: Int {
        results.reduce(0) { $0 + ($1.syncSummary?.imported.updatedCount ?? 0) }
    }
}

/// Determines whether matured dividend payments can be processed safely.
/// Payments must wait until the catalogue has no pending or deferred stocks.
enum MarketDataDividendCataloguePaymentPolicy {
    static func shouldProcess(
        processPayments: Bool,
        pendingCount: Int,
        hasDeferredResults: Bool
    ) -> Bool {
        processPayments && pendingCount == 0 && !hasDeferredResults
    }
}

/// Dividend catalogue adapter over the shared runner.
struct MarketDataDividendCatalogueSyncService {
    private let stockSyncService: MarketDataDividendSyncService
    private let runner: MarketDataCatalogueSyncRunner

    init(
        stockSyncService: MarketDataDividendSyncService = MarketDataDividendSyncService(),
        runner: MarketDataCatalogueSyncRunner = MarketDataCatalogueSyncRunner()
    ) {
        self.stockSyncService = stockSyncService
        self.runner = runner
    }

    func synchroniseActiveStocks(
        from startDate: Date,
        through endDate: Date,
        using provider: MarketDataProvider,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date(),
        forceRefresh: Bool = false,
        processPayments: Bool = true,
        progress: ((Int, Int, String) -> Void)? = nil
    ) async throws -> MarketDataDividendCatalogueSyncSummary {
        let run = try await runner.synchronise(
            from: startDate,
            through: endDate,
            providerIdentifier: provider.identifier,
            dataType: "dividends",
            exchangeCodes: provider.identifier == "london-strategic-edge" ? ["LSE", "AIM"] : nil,
            in: context,
            progress: progress
        ) { stock, stockContext in
            try await stockSyncService.synchronise(
                stock: stock,
                from: startDate,
                through: endDate,
                using: provider,
                in: stockContext,
                fetchedAt: fetchedAt,
                forceRefresh: forceRefresh
            )
        }

        // Once every stock's event history is imported, backfill all matured
        // portfolio dividends in payment-date order. This is deliberately
        // outside the per-stock runner so the dividend allowance is applied
        // chronologically across the complete catalogue.
        let paymentSummary: DividendAutoProcessingSummary
        var paymentProcessingError: String?
        let shouldProcessPayments = MarketDataDividendCataloguePaymentPolicy.shouldProcess(
            processPayments: processPayments,
            pendingCount: run.pendingCount,
            hasDeferredResults: run.results.contains(where: \.isDeferred)
        )

        if shouldProcessPayments {
            do {
                paymentSummary = try await DividendAutoProcessingService()
                    .processMaturedDividends(in: context, asOf: fetchedAt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The catalogue import has already succeeded. Preserve its
                // per-stock results. A batch failure cannot tell us how many
                // individual payments failed, so report it separately.
                dividendCatalogueLogger.error(
                    "Dividend payment backfill failed: \(error.localizedDescription, privacy: .public)"
                )
                paymentProcessingError = error.localizedDescription
                paymentSummary = DividendAutoProcessingSummary(
                    processedCount: 0,
                    alreadyProcessedCount: 0,
                    noEntitlementCount: 0,
                    missingPaymentDateCount: 0,
                    futurePaymentDateCount: 0,
                    nonCashEventCount: 0,
                    beforePortfolioStartCount: 0,
                    noEntitlementDetails: [],
                    failedCount: 0
                )
            }
            dividendCatalogueLogger.info(
                "Dividend backfill processed \(paymentSummary.processedCount), already processed \(paymentSummary.alreadyProcessedCount), without entitlement \(paymentSummary.noEntitlementCount), failed \(paymentSummary.failedCount)"
            )
        } else {
            dividendCatalogueLogger.info(
                "Dividend backfill deferred: requested \(processPayments), pending \(run.pendingCount)"
            )
            paymentSummary = DividendAutoProcessingSummary(
                processedCount: 0,
                alreadyProcessedCount: 0,
                noEntitlementCount: 0,
                missingPaymentDateCount: 0,
                futurePaymentDateCount: 0,
                nonCashEventCount: 0,
                beforePortfolioStartCount: 0,
                noEntitlementDetails: [],
                failedCount: 0
            )
        }

        return MarketDataDividendCatalogueSyncSummary(
            results: run.results.map {
                MarketDataDividendCatalogueSyncItemResult(
                    stockID: $0.stockID,
                    symbol: $0.symbol,
                    companyName: $0.companyName,
                    syncSummary: $0.syncSummary,
                    failureMessage: $0.failureMessage,
                    isDeferred: $0.isDeferred
                )
            },
            pendingCount: run.pendingCount,
            paymentsProcessedCount: paymentSummary.processedCount,
            paymentsFailedCount: paymentSummary.failedCount,
            noEntitlementCount: paymentSummary.noEntitlementCount,
            missingPaymentDateCount: paymentSummary.missingPaymentDateCount,
            futurePaymentDateCount: paymentSummary.futurePaymentDateCount,
            nonCashEventCount: paymentSummary.nonCashEventCount,
            beforePortfolioStartCount: paymentSummary.beforePortfolioStartCount,
            noEntitlementDetails: paymentSummary.noEntitlementDetails,
            paymentsDeferred: !shouldProcessPayments,
            paymentProcessingError: paymentProcessingError
        )
    }
}
