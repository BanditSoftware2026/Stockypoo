import Foundation
import CoreData

enum RealisedGainLossError: Error, LocalizedError, Equatable {
    case missingIdentity
    case invalidTransaction(transactionID: UUID)
    case insufficientShares(
        transactionID: UUID,
        available: Decimal,
        requested: Decimal
    )

    var errorDescription: String? {
        switch self {
        case .missingIdentity:
            return "The portfolio or investment is missing its identifier."
        case .invalidTransaction(let transactionID):
            return "Trade \(transactionID) contains invalid or incomplete values."
        case .insufficientShares(let transactionID, let available, let requested):
            return "Trade \(transactionID) sells \(requested) shares, but only \(available) are held."
        }
    }
}

struct RealisedSaleResult {
    let transactionID: UUID
    let executedAt: Date
    let quantitySold: Decimal
    let grossProceedsGBP: Decimal
    let sellingFeeGBP: Decimal
    let netProceedsGBP: Decimal
    let averageCostPerShareGBP: Decimal
    let costBasisDisposedGBP: Decimal
    let realisedGainLossGBP: Decimal
    let remainingQuantity: Decimal
    let remainingCostBasisGBP: Decimal
}

struct RealisedGainLossSummary {
    let portfolioID: UUID
    let stockID: UUID
    let sales: [RealisedSaleResult]

    var saleCount: Int { sales.count }

    var totalQuantitySold: Decimal {
        sales.reduce(.zero) { $0 + $1.quantitySold }
    }

    var totalGrossProceedsGBP: Decimal {
        sales.reduce(.zero) { $0 + $1.grossProceedsGBP }
    }

    var totalSellingFeesGBP: Decimal {
        sales.reduce(.zero) { $0 + $1.sellingFeeGBP }
    }

    var totalNetProceedsGBP: Decimal {
        sales.reduce(.zero) { $0 + $1.netProceedsGBP }
    }

    var totalCostBasisDisposedGBP: Decimal {
        sales.reduce(.zero) { $0 + $1.costBasisDisposedGBP }
    }

    var totalRealisedGainLossGBP: Decimal {
        sales.reduce(.zero) { $0 + $1.realisedGainLossGBP }
    }
}

/// Calculates realised gains using a pooled average-cost basis for one
/// investment in one portfolio. Trade fees are included in the calculation.
/// The service does not create records, update holdings, or save the context.
struct RealisedGainLossService {

    func calculate(
        for portfolio: Portfolio,
        stock: Stock,
        in context: NSManagedObjectContext
    ) throws -> RealisedGainLossSummary {

        guard let portfolioID = portfolio.id,
              let stockID = stock.id else {
            throw RealisedGainLossError.missingIdentity
        }

        let request = NSFetchRequest<TradeTransaction>(
            entityName: "TradeTransaction"
        )
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )

        let fetchedTransactions = try context.fetch(request)
        let transactions = fetchedTransactions.sorted { lhs, rhs in
            let leftDate = lhs.executedAt ?? .distantPast
            let rightDate = rhs.executedAt ?? .distantPast

            if leftDate != rightDate {
                return leftDate < rightDate
            }

            return lhs.objectID.uriRepresentation().absoluteString
                < rhs.objectID.uriRepresentation().absoluteString
        }

        var heldQuantity = Decimal.zero
        var totalCostBasisGBP = Decimal.zero
        var sales: [RealisedSaleResult] = []

        for transaction in transactions {
            guard let transactionID = transaction.id,
                  let executedAt = transaction.executedAt else {
                throw RealisedGainLossError.invalidTransaction(
                    transactionID: transaction.id ?? UUID()
                )
            }

            let quantity = (transaction.quantity ?? .zero).decimalValue
            let grossValueGBP = (transaction.grossValueGBP ?? .zero).decimalValue
            let feeGBP = (transaction.banditFeeGBP ?? .zero).decimalValue

            guard quantity > .zero,
                  grossValueGBP > .zero,
                  feeGBP >= .zero else {
                throw RealisedGainLossError.invalidTransaction(
                    transactionID: transactionID
                )
            }

            switch transaction.tradeType {
            case .buy:
                heldQuantity += quantity
                totalCostBasisGBP += grossValueGBP + feeGBP

            case .sell:
                guard quantity <= heldQuantity else {
                    throw RealisedGainLossError.insufficientShares(
                        transactionID: transactionID,
                        available: heldQuantity,
                        requested: quantity
                    )
                }

                let netProceedsGBP = grossValueGBP - feeGBP
                guard netProceedsGBP >= .zero, heldQuantity > .zero else {
                    throw RealisedGainLossError.invalidTransaction(
                        transactionID: transactionID
                    )
                }

                let averageCostPerShareGBP = totalCostBasisGBP / heldQuantity
                let costBasisDisposedGBP = averageCostPerShareGBP * quantity
                let realisedGainLossGBP = netProceedsGBP - costBasisDisposedGBP

                heldQuantity -= quantity
                totalCostBasisGBP = heldQuantity == .zero
                    ? .zero
                    : totalCostBasisGBP - costBasisDisposedGBP

                sales.append(
                    RealisedSaleResult(
                        transactionID: transactionID,
                        executedAt: executedAt,
                        quantitySold: quantity,
                        grossProceedsGBP: grossValueGBP,
                        sellingFeeGBP: feeGBP,
                        netProceedsGBP: netProceedsGBP,
                        averageCostPerShareGBP: averageCostPerShareGBP,
                        costBasisDisposedGBP: costBasisDisposedGBP,
                        realisedGainLossGBP: realisedGainLossGBP,
                        remainingQuantity: heldQuantity,
                        remainingCostBasisGBP: totalCostBasisGBP
                    )
                )
            }
        }

        return RealisedGainLossSummary(
            portfolioID: portfolioID,
            stockID: stockID,
            sales: sales
        )
    }
}
