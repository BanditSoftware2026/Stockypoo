import Foundation
import CoreData

enum RealisedGainLossProcessingError: Error, LocalizedError, Equatable {
    case invalidTaxRate
    case mismatchedSummary
    case missingSaleTransaction(transactionID: UUID)
    case invalidSaleTransaction(transactionID: UUID)
    case alreadyProcessed(transactionID: UUID)

    var errorDescription: String? {
        switch self {
        case .invalidTaxRate:
            return "The estimated capital gains tax rate must be between 0 and 1."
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

/// Creates one capital-gains tax record for each realised sale.
/// A positive taxable amount represents a gain; a negative amount preserves a loss.
/// Estimated tax is applied only to positive gains.
/// This service does not change cash or holdings and does not save the context.
struct RealisedGainLossProcessingService {

    func process(
        _ summary: RealisedGainLossSummary,
        for portfolio: Portfolio,
        stock: Stock,
        estimatedCapitalGainsTaxRate: Decimal,
        taxRulesVersion: String = "simulation-v1",
        in context: NSManagedObjectContext
    ) throws -> RealisedGainLossProcessingResult {

        guard estimatedCapitalGainsTaxRate >= .zero,
              estimatedCapitalGainsTaxRate <= 1 else {
            throw RealisedGainLossProcessingError.invalidTaxRate
        }

        guard portfolio.id == summary.portfolioID,
              stock.id == summary.stockID else {
            throw RealisedGainLossProcessingError.mismatchedSummary
        }

        // Validate every sale before inserting any tax records. This prevents
        // a duplicate or stale sale halfway through the batch leaving a partial result.
        var validatedSales: [(RealisedSaleResult, TradeTransaction)] = []

        for sale in summary.sales {
            let request = NSFetchRequest<TradeTransaction>(
                entityName: "TradeTransaction"
            )
            request.fetchLimit = 1
            request.predicate = NSPredicate(
                format: "id == %@",
                sale.transactionID as NSUUID
            )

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

            let duplicateRequest = NSFetchRequest<TaxTransaction>(
                entityName: "TaxTransaction"
            )
            duplicateRequest.fetchLimit = 1
            duplicateRequest.predicate = NSPredicate(
                format: "portfolio == %@ AND relatedTransaction == %@ AND eventTypeRawValue == %@",
                portfolio,
                transaction,
                TaxEventType.capitalGain.rawValue
            )

            guard try context.fetch(duplicateRequest).isEmpty else {
                throw RealisedGainLossProcessingError.alreadyProcessed(
                    transactionID: sale.transactionID
                )
            }

            validatedSales.append((sale, transaction))
        }

        let taxTransactions = validatedSales.map { sale, transaction in
            let gain = sale.realisedGainLossGBP
            let taxableAmount = gain
            let estimatedTax = gain > .zero
                ? gain * estimatedCapitalGainsTaxRate
                : .zero

            return TaxTransaction(
                context: context,
                portfolio: portfolio,
                relatedTransaction: transaction,
                eventType: .capitalGain,
                taxableAmountGBP: taxableAmount,
                estimatedTaxGBP: estimatedTax,
                taxYear: ukTaxYear(for: sale.executedAt),
                taxRulesVersion: taxRulesVersion
            )
        }

        return RealisedGainLossProcessingResult(
            taxTransactions: taxTransactions
        )
    }

    private func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let year = calendar.component(.year, from: date)
        let startOfTaxYear = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= startOfTaxYear ? year : year - 1
        let endYear = (startYear + 1) % 100

        return String(format: "%d/%02d", startYear, endYear)
    }
}
