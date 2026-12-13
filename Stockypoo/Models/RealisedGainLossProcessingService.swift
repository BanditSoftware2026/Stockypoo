import Foundation
import CoreData

enum RealisedGainLossProcessingError: Error, LocalizedError, Equatable {
    case invalidTaxRate
    case invalidAnnualExemption
    case mismatchedSummary
    case missingSaleTransaction(transactionID: UUID)
    case invalidSaleTransaction(transactionID: UUID)
    case alreadyProcessed(transactionID: UUID)

    var errorDescription: String? {
        switch self {
        case .invalidTaxRate:
            return "The estimated capital gains tax rate must be between 0 and 1."
        case .invalidAnnualExemption:
            return "The annual capital gains exemption cannot be negative."
        case .mismatchedSummary:
            return "The realised gain summary does not belong to this portfolio and investment."
        case .missingSaleTransaction(let transactionID):
            return "The sale transaction \(transactionID) could not be found."
        case .invalidSaleTransaction(let transactionID):
            return "Transaction \(transactionID) is not a valid completed sale."
        case .alreadyProcessed(let transactionID):
            return "The sale transaction \(transactionID) has already been processed for tax."
        }
    }
}

struct RealisedGainLossProcessingResult {
    let taxTransactions: [TaxTransaction]

    var processedSaleCount: Int { taxTransactions.count }

    var totalRealisedGainLossGBP: Decimal {
        taxTransactions.reduce(.zero) {
            $0 + (($1.taxableAmountGBP ?? .zero).decimalValue)
        }
    }

    var totalEstimatedTaxGBP: Decimal {
        taxTransactions.reduce(.zero) {
            $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
        }
    }
}

/// Rebuilds capital-gains tax records for one UK tax year across every
/// portfolio in this local installation. The annual exemption is shared
/// across those portfolios. Records remain linked to their originating sale
/// and portfolio. This service does not save the context.
struct RealisedGainLossProcessingService {

    static let defaultAnnualExemptionGBP: Decimal = 5_000
    static let defaultCapitalGainsTaxRate: Decimal = 0.40

    func process(
        _ summary: RealisedGainLossSummary,
        for portfolio: Portfolio,
        stock: Stock,
        estimatedCapitalGainsTaxRate: Decimal? = nil,
        annualExemptionGBP: Decimal? = nil,
        taxYearDate: Date? = nil,
        taxRulesVersion: String? = nil,
        in context: NSManagedObjectContext
    ) throws -> RealisedGainLossProcessingResult {

        guard portfolio.id == summary.portfolioID,
              stock.id == summary.stockID else {
            throw RealisedGainLossProcessingError.mismatchedSummary
        }

        // Confirm that every sale supplied by the caller still matches the ledger.
        // The sale service passes the freshly recalculated stock history here.
        for sale in summary.sales {
            let request = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "id == %@", sale.transactionID as NSUUID)

            guard let transaction = try context.fetch(request).first else {
                throw RealisedGainLossProcessingError.missingSaleTransaction(
                    transactionID: sale.transactionID
                )
            }

            let quantity = (transaction.quantity ?? .zero).decimalValue
            let grossValueGBP = (transaction.grossValueGBP ?? .zero).decimalValue
            let feeGBP = (transaction.banditFeeGBP ?? .zero).decimalValue

            guard transaction.portfolio == portfolio,
                  transaction.stock == stock,
                  transaction.status == .completed,
                  transaction.tradeType == .sell,
                  transaction.executedAt == sale.executedAt,
                  quantity == sale.quantitySold,
                  grossValueGBP == sale.grossProceedsGBP,
                  feeGBP == sale.sellingFeeGBP else {
                throw RealisedGainLossProcessingError.invalidSaleTransaction(
                    transactionID: sale.transactionID
                )
            }
        }

        guard let taxDate = taxYearDate ?? summary.sales.last?.executedAt else {
            return RealisedGainLossProcessingResult(taxTransactions: [])
        }

        let taxYear = ukTaxYear(for: taxDate)
        let (yearStart, yearEnd) = taxYearBounds(containing: taxDate)

        let rulesRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        rulesRequest.fetchLimit = 1
        rulesRequest.predicate = NSPredicate(format: "taxYear == %@", taxYear)
        let storedRules = try context.fetch(rulesRequest).first

        let resolvedTaxRate = estimatedCapitalGainsTaxRate
            ?? storedRules?.capitalGainsTaxRate?.decimalValue
            ?? Self.defaultCapitalGainsTaxRate
        let resolvedExemption = annualExemptionGBP
            ?? storedRules?.annualCGTExemptionGBP?.decimalValue
            ?? Self.defaultAnnualExemptionGBP
        let resolvedRulesVersion = taxRulesVersion
            ?? storedRules?.rulesVersion
            ?? "simulation-v2"

        guard (0...1).contains(resolvedTaxRate) else {
            throw RealisedGainLossProcessingError.invalidTaxRate
        }
        guard resolvedExemption >= .zero else {
            throw RealisedGainLossProcessingError.invalidAnnualExemption
        }

        // Get all completed trades in this installation, then select the sales
        // in the relevant UK tax year. Group by portfolio and investment so
        // each ledger is replayed with its own split history and cost basis.
        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeRequest.predicate = NSPredicate(
            format: "statusRawValue == %@",
            TransactionStatus.completed.rawValue
        )
        let allTrades = try context.fetch(tradeRequest)
        let relevantSales = allTrades.filter { transaction in
            guard transaction.tradeType == .sell,
                  let date = transaction.executedAt else { return false }
            return date >= yearStart && date < yearEnd
        }

        var groups: [String: (Portfolio, Stock)] = [:]
        for transaction in relevantSales {
            guard let salePortfolio = transaction.portfolio,
                  let saleStock = transaction.stock else { continue }
            let key = salePortfolio.objectID.uriRepresentation().absoluteString
                + "|" + saleStock.objectID.uriRepresentation().absoluteString
            groups[key] = (salePortfolio, saleStock)
        }

        var realisedSales: [(RealisedSaleResult, TradeTransaction)] = []
        for (_, pair) in groups {
            let history = try RealisedGainLossService().calculate(
                for: pair.0,
                stock: pair.1,
                in: context
            )
            let transactionsByID = Dictionary(
                uniqueKeysWithValues: relevantSales.compactMap { transaction -> (UUID, TradeTransaction)? in
                    guard transaction.portfolio == pair.0,
                          transaction.stock == pair.1,
                          let id = transaction.id else { return nil }
                    return (id, transaction)
                }
            )

            for sale in history.sales where sale.executedAt >= yearStart && sale.executedAt < yearEnd {
                guard let transaction = transactionsByID[sale.transactionID] else { continue }
                realisedSales.append((sale, transaction))
            }
        }

        realisedSales.sort {
            if $0.0.executedAt != $1.0.executedAt {
                return $0.0.executedAt < $1.0.executedAt
            }
            return $0.0.transactionID.uuidString < $1.0.transactionID.uuidString
        }

        // Replace this year's previous CGT estimates, allowing earlier sales
        // and later losses to revise the shared annual liability without
        // creating duplicate tax records.
        let existingRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
        existingRequest.predicate = NSPredicate(
            format: "taxYear == %@ AND eventTypeRawValue == %@",
            taxYear,
            TaxEventType.capitalGain.rawValue
        )
        for record in try context.fetch(existingRequest) {
            context.delete(record)
        }

        var cumulativeRealisedGain = Decimal.zero
        var previousLiability = Decimal.zero
        var taxTransactions: [TaxTransaction] = []

        for (sale, transaction) in realisedSales {
            cumulativeRealisedGain += sale.realisedGainLossGBP
            let taxableGains = max(.zero, cumulativeRealisedGain - resolvedExemption)
            let cumulativeLiability = taxableGains * resolvedTaxRate
            let incrementalTax = cumulativeLiability - previousLiability
            previousLiability = cumulativeLiability

            let record = TaxTransaction(
                context: context,
                portfolio: transaction.portfolio!,
                relatedTransaction: transaction,
                eventType: .capitalGain,
                taxableAmountGBP: sale.realisedGainLossGBP,
                estimatedTaxGBP: incrementalTax,
                taxYear: taxYear,
                taxRulesVersion: resolvedRulesVersion
            )
            taxTransactions.append(record)
        }

        // The portfolio reserve is the net total of all its tax records.
        // This includes dividend estimates already recorded by the simulator.
        let portfolioRequest = NSFetchRequest<Portfolio>(entityName: "Portfolio")
        for item in try context.fetch(portfolioRequest) {
            let recordRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
            recordRequest.predicate = NSPredicate(format: "portfolio == %@", item)
            let records = try context.fetch(recordRequest)
            let reserve = records.reduce(Decimal.zero) {
                $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
            }
            item.taxReserveGBP = NSDecimalNumber(decimal: reserve)
        }

        return RealisedGainLossProcessingResult(taxTransactions: taxTransactions)
    }

    private func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }

    private func taxYearBounds(containing date: Date) -> (Date, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let thisYearStart = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= thisYearStart ? year : year - 1
        let start = calendar.date(
            from: DateComponents(year: startYear, month: 4, day: 6)
        )!
        let end = calendar.date(
            from: DateComponents(year: startYear + 1, month: 4, day: 6)
        )!
        return (start, end)
    }
}
