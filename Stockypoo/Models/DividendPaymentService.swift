import Foundation
import CoreData
import OSLog

private let dividendPaymentLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
    category: "DividendPayment"
)

enum DividendPaymentError: Error, LocalizedError, Equatable {
    case invalidPaymentDate
    case paymentDateNotReached
    case invalidCalculation
    case alreadyProcessed

    var errorDescription: String? {
        switch self {
        case .invalidPaymentDate:
            return "The dividend does not have a payment date."
        case .paymentDateNotReached:
            return "The dividend payment date has not yet been reached."
        case .invalidCalculation:
            return "The dividend calculation does not match this portfolio or contains invalid amounts."
        case .alreadyProcessed:
            return "This dividend has already been paid into this portfolio."
        }
    }
}

struct DividendPaymentResult {
    let dividendRecord: DividendRecord
    let taxTransaction: TaxTransaction
}

/// Posts a calculated dividend to a simulated portfolio.
/// Call on the managed-object context's queue. The caller is responsible for saving.
struct DividendPaymentService {

    func process(
        _ calculation: DividendCalculation,
        for portfolio: Portfolio,
        stock: Stock,
        processingDate: Date = Date(),
        taxRulesVersion: String? = nil,
        in context: NSManagedObjectContext
    ) throws -> DividendPaymentResult {

        guard let portfolioID = portfolio.id,
              let stockID = stock.id,
              portfolioID == calculation.portfolioID,
              stockID == calculation.stockID,
              calculation.sharesHeld > .zero,
              calculation.grossAmountGBP >= .zero,
              calculation.withholdingTaxGBP >= .zero,
              calculation.estimatedDividendTaxGBP >= .zero,
              calculation.netAmountGBP >= .zero,
              calculation.netAmountGBP
                == calculation.grossAmountGBP
                    - calculation.withholdingTaxGBP
                    - calculation.estimatedDividendTaxGBP else {
            throw DividendPaymentError.invalidCalculation
        }

        guard let paymentDate = calculation.paymentDate else {
            throw DividendPaymentError.invalidPaymentDate
        }

        guard paymentDate <= processingDate else {
            throw DividendPaymentError.paymentDateNotReached
        }

        let duplicateRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        duplicateRequest.fetchLimit = 1
        duplicateRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND dividendEventID == %@",
            portfolio,
            calculation.dividendEventID as NSUUID
        )

        guard try context.fetch(duplicateRequest).isEmpty else {
            throw DividendPaymentError.alreadyProcessed
        }

        let record = DividendRecord(
            context: context,
            portfolio: portfolio,
            stock: stock,
            dividendEventID: calculation.dividendEventID,
            sharesHeld: calculation.sharesHeld,
            grossAmountGBP: calculation.grossAmountGBP,
            withholdingTaxGBP: calculation.withholdingTaxGBP,
            estimatedDividendTaxGBP: calculation.estimatedDividendTaxGBP,
            paymentDate: paymentDate
        )

        let taxYear = ukTaxYear(for: paymentDate)
        let rulesRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        rulesRequest.fetchLimit = 1
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", taxYear)
        let storedRules = try context.fetch(rulesRequest).first
        let resolvedRulesVersion = taxRulesVersion
            ?? storedRules?.rulesVersion
            ?? "simulation-v1"

        let taxTransaction = TaxTransaction(
            context: context,
            portfolio: portfolio,
            eventType: .dividend,
            taxableAmountGBP: calculation.taxableDividendAmountGBP,
            estimatedTaxGBP: calculation.estimatedDividendTaxGBP,
            taxYear: taxYear,
            taxRulesVersion: resolvedRulesVersion,
            dividendRecordID: record.id
        )

        let currentCash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
        portfolio.cashBalanceGBP = NSDecimalNumber(
            decimal: currentCash + calculation.netAmountGBP
        )

        return DividendPaymentResult(
            dividendRecord: record,
            taxTransaction: taxTransaction
        )
    }

    private func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!

        let year = calendar.component(.year, from: date)
        let startOfTaxYear = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= startOfTaxYear ? year : year - 1
        let endYear = (startYear + 1) % 100

        return String(format: "%d/%02d", startYear, endYear)
    }
}


struct DividendAutoProcessingSummary {
    let processedCount: Int
    let alreadyProcessedCount: Int
    let noEntitlementCount: Int
    let missingPaymentDateCount: Int
    let futurePaymentDateCount: Int
    let nonCashEventCount: Int
    let beforePortfolioStartCount: Int
    let noEntitlementDetails: [String]
    let failedCount: Int
}

/// Backfills every matured cash dividend for every portfolio from the imported
/// market-event and completed-trade ledgers. Re-running is safe: each
/// portfolio/event pair is posted at most once.
struct DividendAutoProcessingService {

    private struct PaymentJob {
        let eventID: UUID
        let portfolioID: UUID
        let stockID: UUID
        let paymentDate: Date
        let currencyCode: String
    }

    func processMaturedDividends(
        in context: NSManagedObjectContext,
        asOf processingDate: Date = Date()
    ) async throws -> DividendAutoProcessingSummary {
        let preparation = try await context.perform {
            let portfolioRequest = NSFetchRequest<Portfolio>(entityName: "Portfolio")
            let portfolios = try context.fetch(portfolioRequest)

            let eventRequest = NSFetchRequest<MarketDividendEvent>(
                entityName: "MarketDividendEvent"
            )
            eventRequest.predicate = NSPredicate(
                format: "exDate <= %@ AND amountPerShare > 0",
                processingDate as NSDate
            )
            eventRequest.sortDescriptors = [
                NSSortDescriptor(key: "paymentDate", ascending: true),
                NSSortDescriptor(key: "exDate", ascending: true)
            ]
            let events = try context.fetch(eventRequest)

            var jobs: [PaymentJob] = []
            var alreadyProcessedCount = 0
            var noEntitlementCount = 0
            var missingPaymentDateCount = 0
            var futurePaymentDateCount = 0
            var nonCashEventCount = 0
            var beforePortfolioStartCount = 0
            var noEntitlementDetails: [String] = []

            for event in events {
                guard event.eventTypeRawValue == "cash" else {
                    nonCashEventCount += 1
                    continue
                }
                guard let paymentDate = event.paymentDate else {
                    missingPaymentDateCount += 1
                    continue
                }
                guard paymentDate <= processingDate else {
                    futurePaymentDateCount += 1
                    continue
                }
                guard let eventID = event.id,
                      let exDate = event.exDate,
                      let stock = event.stock,
                      let currencyCode = event.currencyCode,
                      !currencyCode.isEmpty else {
                    continue
                }

                for portfolio in portfolios {
                    guard let portfolioID = portfolio.id,
                          let stockID = stock.id else {
                        continue
                    }

                    if let portfolioStart = portfolio.startDate,
                       UTCDateBoundary.startOfDay(for: exDate) < UTCDateBoundary.startOfDay(for: portfolioStart) {
                        beforePortfolioStartCount += 1
                        continue
                    }

                    let duplicateRequest = NSFetchRequest<DividendRecord>(
                        entityName: "DividendRecord"
                    )
                    duplicateRequest.fetchLimit = 1
                    duplicateRequest.predicate = NSPredicate(
                        format: "portfolio == %@ AND dividendEventID == %@",
                        portfolio,
                        eventID as NSUUID
                    )
                    let existingRecords = try context.fetch(duplicateRequest)
                    if !existingRecords.isEmpty {
                        alreadyProcessedCount += 1
                        continue
                    }

                    let sharesHeld: Decimal
                    do {
                        sharesHeld = try InvestmentShareHistory().sharesHeld(
                            by: portfolio,
                            in: stock,
                            before: exDate,
                            in: context
                        )
                    } catch {
                        noEntitlementCount += 1
                        let portfolioName = portfolio.name ?? "Portfolio"
                        let stockSymbol = stock.symbol ?? "Stock"
                        let exDateText = exDate.formatted(date: .abbreviated, time: .omitted)
                        let portfolioName = portfolio.name ?? "Portfolio"
                        let stockSymbol = stock.symbol ?? "Stock"
                        let exDateText = exDate.formatted(date: .abbreviated, time: .omitted)
                        noEntitlementDetails.append(
                            "\(portfolioName) / \(stockSymbol) — \(exDateText): 0 shares held before ex-date"
                        continue
                    }
                    guard sharesHeld > .zero else {
                        noEntitlementCount += 1
                        noEntitlementDetails.append(
                            "\(portfolio.name ?? \"Portfolio\") / \(stock.symbol ?? \"Stock\") — \(exDate.formatted(date: .abbreviated, time: .omitted)): 0 shares held before ex-date"
                        )
                        continue
                    }

                    jobs.append(
                        PaymentJob(
                            eventID: eventID,
                            portfolioID: portfolioID,
                            stockID: stockID,
                            paymentDate: paymentDate,
                            currencyCode: currencyCode
                        )
                    )
                }
            }

            return (jobs, alreadyProcessedCount, noEntitlementCount, missingPaymentDateCount, futurePaymentDateCount, nonCashEventCount, beforePortfolioStartCount, noEntitlementDetails)
        }

        let fxRequests = Set(preparation.0.compactMap { job -> HistoricalExchangeRateRequest? in
            let currency = MarketDataCurrencyCode.normalized(job.currencyCode)
            guard currency != "GBP",
                  !MarketDataCurrencyCode.isPence(job.currencyCode) else {
                return nil
            }
            return HistoricalExchangeRateRequest(
                currencyCode: currency,
                date: job.paymentDate
            )
        })
        do {
            try await ExchangeRatePreparationService().prepareRates(
                for: fxRequests,
                in: context
            )
        } catch {
            // Continue with rates already cached; only the affected dividends
            // will remain pending when their historical FX rate is unavailable.
            dividendPaymentLogger.error(
                "Historical FX preparation failed: \(error.localizedDescription, privacy: .public)"
            )
        }

        return try await context.perform {
            var processedCount = 0
            var failedCount = 0
            var earliestPaymentByPortfolio: [NSManagedObjectID: Date] = [:]
            var affectedPortfolios: [NSManagedObjectID: Portfolio] = [:]

            for job in preparation.0 {
                // Re-fetch by stable model UUIDs after the asynchronous FX
                // preparation. Managed-object IDs are store-specific and can
                // become unresolvable across contexts/store resets (notably
                // with in-memory stores used by tests).
                let eventRequest = NSFetchRequest<MarketDividendEvent>(
                    entityName: "MarketDividendEvent"
                )
                eventRequest.fetchLimit = 1
                eventRequest.predicate = NSPredicate(format: "id == %@", job.eventID as NSUUID)

                let portfolioRequest = NSFetchRequest<Portfolio>(entityName: "Portfolio")
                portfolioRequest.fetchLimit = 1
                portfolioRequest.predicate = NSPredicate(
                    format: "id == %@",
                    job.portfolioID as NSUUID
                )

                let stockRequest = NSFetchRequest<Stock>(entityName: "Stock")
                stockRequest.fetchLimit = 1
                stockRequest.predicate = NSPredicate(format: "id == %@", job.stockID as NSUUID)

                guard let event = try context.fetch(eventRequest).first,
                      let portfolio = try context.fetch(portfolioRequest).first,
                      let stock = try context.fetch(stockRequest).first else {
                    failedCount += 1
                    dividendPaymentLogger.error(
                        "Could not reload dividend job \(job.eventID.uuidString, privacy: .public) for portfolio \(job.portfolioID.uuidString, privacy: .public)"
                    )
                    continue
                }

                let insertedBefore = context.insertedObjects
                do {
                    let calculation = try DividendCalculationService().calculate(
                        event: event,
                        for: portfolio,
                        in: context
                    )
                    _ = try DividendPaymentService().process(
                        calculation,
                        for: portfolio,
                        stock: stock,
                        processingDate: processingDate,
                        in: context
                    )
                } catch {
                    for insertedObject in context.insertedObjects.subtracting(insertedBefore) {
                        context.delete(insertedObject)
                    }
                    failedCount += 1
                    dividendPaymentLogger.error(
                        "Could not post dividend for \(stock.symbol ?? "Stock", privacy: .public) on \(job.paymentDate.ISO8601Format(), privacy: .public): \(error.localizedDescription, privacy: .public)"
                    )
                    continue
                }

                processedCount += 1
                affectedPortfolios[portfolio.objectID] = portfolio
                let currentEarliest = earliestPaymentByPortfolio[portfolio.objectID]
                earliestPaymentByPortfolio[portfolio.objectID] = min(
                    currentEarliest ?? job.paymentDate,
                    job.paymentDate
                )
            }

            let cashHistory = PortfolioCashHistoryService()
            let snapshotService = PortfolioPerformanceSnapshotService()

            for (portfolioID, portfolio) in affectedPortfolios {
                let currentCash = try cashHistory.cashBalance(
                    for: portfolio,
                    asOf: processingDate,
                    in: context
                )
                portfolio.cashBalanceGBP = NSDecimalNumber(decimal: currentCash)

                if let earliestPaymentDate = earliestPaymentByPortfolio[portfolioID] {
                    try snapshotService.rebuildSnapshots(
                        for: portfolio,
                        from: earliestPaymentDate,
                        using: cashHistory,
                        in: context
                    )
                }
            }

            if context.hasChanges {
                try context.save()
            }

            return DividendAutoProcessingSummary(
                processedCount: processedCount,
                alreadyProcessedCount: preparation.1,
                noEntitlementCount: preparation.2,
                missingPaymentDateCount: preparation.3,
                futurePaymentDateCount: preparation.4,
                nonCashEventCount: preparation.5,
                beforePortfolioStartCount: preparation.6,
                noEntitlementDetails: preparation.7,
                failedCount: failedCount
            )
        }
    }
}
