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
        withholdingEstimate: DividendWithholdingEstimate? = nil,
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

        let duplicateRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        duplicateRequest.fetchLimit = 1
        duplicateRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND dividendEventID == %@",
            portfolio,
            calculation.dividendEventID as NSUUID
        )

        guard try context.fetch(duplicateRequest).isEmpty else {
            throw DividendPaymentError.alreadyProcessed
        }

        // The estimate is deducted from cash and credited against UK tax.
        let posted = withholdingEstimate.map {
            calculation.deductingEstimatedWithholding(
                $0.amount * calculation.exchangeRateToGBP
            )
        } ?? calculation

        let record = DividendRecord(
            context: context,
            portfolio: portfolio,
            stock: stock,
            dividendEventID: calculation.dividendEventID,
            sharesHeld: calculation.sharesHeld,
            grossAmountGBP: calculation.grossAmountGBP,
            withholdingTaxGBP: posted.withholdingTaxGBP,
            estimatedDividendTaxGBP: posted.estimatedDividendTaxGBP,
            paymentDate: paymentDate
        )

        // Kept alongside the deduction to show the rate and dataset used.
        if let estimate = withholdingEstimate {
            record.withholdingEstimateRate = NSDecimalNumber(decimal: estimate.rate)
            record.withholdingEstimateAmountGBP = NSDecimalNumber(
                decimal: estimate.amount * calculation.exchangeRateToGBP
            )
            record.withholdingEstimateCountryCode = estimate.countryCode
            record.withholdingEstimateDatasetVersion = estimate.datasetVersion
        }

        let taxYear = ukTaxYear(for: paymentDate)
        let rulesRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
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
            estimatedTaxGBP: posted.estimatedDividendTaxGBP,
            taxYear: taxYear,
            taxRulesVersion: resolvedRulesVersion,
            dividendRecordID: record.id
        )

        let currentCash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
        portfolio.cashBalanceGBP = NSDecimalNumber(
            decimal: currentCash + posted.netAmountGBP
        )
        try portfolio.refreshTaxPaidTotal(in: context)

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



/// Chooses the date a dividend is treated as paid. A provider date on or after
/// the ex-date always wins. London dividends without one are estimated.
struct DividendPaymentDatePolicy {
    static let defaultLagDays = 30

    /// `knownLags` are the ex-date to payment-date gaps, in days, of the same
    /// stock's other dividends. Their median is preferred to the default.
    static func paymentDate(
        reported: Date?,
        exDate: Date,
        exchangeCode: String?,
        knownLags: [Int]
    ) -> Date? {
        if let reported,
           UTCDateBoundary.startOfDay(for: reported) >= UTCDateBoundary.startOfDay(for: exDate) {
            return reported
        }
        guard ["LSE", "AIM"].contains(exchangeCode?.uppercased() ?? "") else {
            return nil
        }
        let sorted = knownLags.filter { (0...120).contains($0) }.sorted()
        let lag = sorted.isEmpty ? defaultLagDays : sorted[sorted.count / 2]
        return exDate.addingTimeInterval(TimeInterval(lag) * 86_400)
    }

    static func paymentDate(for event: MarketDividendEvent) -> Date? {
        guard let exDate = event.exDate else { return event.paymentDate }
        let siblings = event.stock.flatMap { stock -> [MarketDividendEvent]? in
            let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
            request.predicate = NSPredicate(format: "stock == %@", stock)
            return try? event.managedObjectContext?.fetch(request)
        } ?? []
        let lags = siblings.compactMap { sibling -> Int? in
            guard let ex = sibling.exDate, let paid = sibling.paymentDate else { return nil }
            return Int(paid.timeIntervalSince(ex) / 86_400)
        }
        return paymentDate(
            reported: event.paymentDate,
            exDate: exDate,
            exchangeCode: event.stock?.exchangeCode,
            knownLags: lags
        )
    }
}

enum ManualDividendError: LocalizedError, Equatable {
    case invalidAmount
    case paymentBeforeExDate
    case alreadyExists

    var errorDescription: String? {
        switch self {
        case .invalidAmount: return "Enter a dividend amount greater than zero."
        case .paymentBeforeExDate: return "The payment date cannot be before the ex-date."
        case .alreadyExists: return "This stock already has a dividend on that ex-date."
        }
    }
}

/// Stores a dividend typed in by the user. It is credited by
/// DividendAutoProcessingService in the same way as a synced one.
struct ManualDividendService {
    static let sourceIdentifier = "manual"

    /// The caller is responsible for saving.
    func add(
        stock: Stock,
        exDate: Date,
        paymentDate: Date,
        amountPerShare: Decimal,
        in context: NSManagedObjectContext
    ) throws -> MarketDividendEvent {
        guard amountPerShare > .zero else { throw ManualDividendError.invalidAmount }
        let exDay = Self.utcDay(exDate)
        let paymentDay = Self.utcDay(paymentDate)
        guard paymentDay >= exDay else { throw ManualDividendError.paymentBeforeExDate }

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND exDate >= %@ AND exDate < %@",
            stock, exDay as NSDate, exDay.addingTimeInterval(86_400) as NSDate
        )
        guard try context.count(for: request) == 0 else {
            throw ManualDividendError.alreadyExists
        }

        let event = MarketDividendEvent(context: context)
        event.id = UUID()
        event.stock = stock
        event.exDate = exDay
        event.paymentDate = paymentDay
        let definition = stock.manualDividendDefinition
        event.amountPerShare = NSDecimalNumber(decimal: amountPerShare)
        event.currencyCode = definition.currencyCode
        event.eventTypeRawValue = "cash"
        event.sourceIdentifier = Self.sourceIdentifier
        return event
    }

    /// Identifies a stock's dividends on one ex-date.
    static func dayKey(for event: MarketDividendEvent) -> String? {
        guard let stockID = event.stock?.id, let exDate = event.exDate else { return nil }
        let day = UTCDateBoundary.startOfDay(for: exDate).timeIntervalSince1970
        return "\(stockID.uuidString)|\(day)"
    }

    /// The calendar day the user picked, as midnight UTC like synced events.
    static func utcDay(_ date: Date, pickedIn local: Calendar = .current) -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = local.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0)!
        return gregorian.date(from: day)!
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

    var loadWithholdingRates: () async -> DividendWithholdingRateDataset? = {
        try? await DividendWithholdingRateService().load()
    }

    private struct PaymentJob {
        let eventID: UUID
        let portfolioID: UUID
        let stockID: UUID
        let paymentDate: Date
        let currencyCode: String
        let countryCode: String?
    }

    func processMaturedDividends(
        in context: NSManagedObjectContext,
        asOf processingDate: Date = Date()
    ) async throws -> DividendAutoProcessingSummary {
        // The explicit type keeps Swift on the throwing, value-returning
        // overload of perform.
        let preparation: ([PaymentJob], Int, Int, Int, Int, Int, Int, [String]) = try await context.perform {
            let portfolioRequest: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
            let portfolios = try context.fetch(portfolioRequest)

            let eventRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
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

            // A hand-entered dividend replaces any later synced copy of it.
            let manualKeys = Set(events
                .filter { $0.sourceIdentifier == ManualDividendService.sourceIdentifier }
                .compactMap { ManualDividendService.dayKey(for: $0) })

            for event in events {
                if event.sourceIdentifier != ManualDividendService.sourceIdentifier,
                   let key = ManualDividendService.dayKey(for: event), manualKeys.contains(key) {
                    alreadyProcessedCount += 1
                    continue
                }
                guard event.eventTypeRawValue == "cash" else {
                    nonCashEventCount += 1
                    continue
                }
                guard let paymentDate = DividendPaymentDatePolicy.paymentDate(for: event) else {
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

                    let duplicateRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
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
                        noEntitlementDetails.append(
                            "\(portfolioName) / \(stockSymbol) — \(exDateText): invalid share history (\(error.localizedDescription))"
                        )
                        continue
                    }

                    guard sharesHeld > .zero else {
                        noEntitlementCount += 1
                        let portfolioName = portfolio.name ?? "Portfolio"
                        let stockSymbol = stock.symbol ?? "Stock"
                        let exDateText = exDate.formatted(date: .abbreviated, time: .omitted)
                        noEntitlementDetails.append(
                            "\(portfolioName) / \(stockSymbol) — \(exDateText): 0 shares held before ex-date"
                        )
                        continue
                    }

                    jobs.append(
                        PaymentJob(
                            eventID: eventID,
                            portfolioID: portfolioID,
                            stockID: stockID,
                            paymentDate: paymentDate,
                            currencyCode: currencyCode,
                            countryCode: stock.countryCode
                        )
                    )
                }
            }

            return (jobs, alreadyProcessedCount, noEntitlementCount, missingPaymentDateCount, futurePaymentDateCount, nonCashEventCount, beforePortfolioStartCount, noEntitlementDetails)
        }

        let fxRequests = Set(preparation.0.compactMap { job -> HistoricalExchangeRateRequest? in
            let currency = MarketDataCurrencyCode.normalized(job.currencyCode)
            guard currency != CurrencyCode.gbp,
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

        let needsWithholdingRates = preparation.0.contains {
            let country = ($0.countryCode ?? "").uppercased()
            return !country.isEmpty && country != "GB"
        }
        let needsBackfill = try await context.perform {
            try DividendWithholdingBackfillService().hasCandidates(in: context)
        }
        let withholdingRates = needsWithholdingRates || needsBackfill
            ? await loadWithholdingRates()
            : nil

        return try await context.perform {
            var processedCount = 0
            var failedCount = 0
            var earliestPaymentByPortfolio: [NSManagedObjectID: Date] = [:]
            var affectedPortfolios: [NSManagedObjectID: Portfolio] = [:]

            for job in preparation.0.sorted(by: { $0.paymentDate < $1.paymentDate }) {
                // Re-fetch by stable model UUIDs after the asynchronous FX
                // preparation. Managed-object IDs are store-specific and can
                // become unresolvable across contexts/store resets (notably
                // with in-memory stores used by tests).
                let eventRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
                eventRequest.fetchLimit = 1
                eventRequest.predicate = NSPredicate(format: "id == %@", job.eventID as NSUUID)

                let portfolioRequest: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
                portfolioRequest.fetchLimit = 1
                portfolioRequest.predicate = NSPredicate(
                    format: "id == %@",
                    job.portfolioID as NSUUID
                )

                let stockRequest: NSFetchRequest<Stock> = Stock.fetchRequest()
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
                        paymentDate: job.paymentDate,
                        in: context
                    )
                    let withholding = DividendWithholdingCalculator().calculate(
                        DividendWithholdingInput(
                            countryCode: stock.countryCode,
                            grossAmount: calculation.grossAmount,
                            actualWithholding: nil,
                            frankedFraction: nil,
                            isSpecialDistribution: ((event.value(forKey: "dividendType") as? String) ?? "")
                                .localizedCaseInsensitiveContains("special"),
                            isKnownADR: false,
                            paymentDate: job.paymentDate
                        ),
                        using: withholdingRates
                    )
                    var estimate: DividendWithholdingEstimate?
                    if case .estimate(let value) = withholding {
                        estimate = value
                    }
                    _ = try DividendPaymentService().process(
                        calculation,
                        for: portfolio,
                        stock: stock,
                        processingDate: processingDate,
                        withholdingEstimate: estimate,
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
                let currentCash = try cashHistory.currentCashBalance(
                    for: portfolio,
                    now: processingDate,
                    in: context
                )
                portfolio.cashBalanceGBP = NSDecimalNumber(decimal: currentCash)

                if let earliestPaymentDate = earliestPaymentByPortfolio[portfolioID] {
                    try snapshotService.repairSnapshots(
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

            if let withholdingRates,
               try DividendWithholdingBackfillService().backfill(
                   in: context,
                   using: withholdingRates
               ) > 0 {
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

