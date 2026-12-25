import Foundation
import CoreData

enum RealisedGainLossError: Error, LocalizedError, Equatable {
    case missingIdentity
    case invalidSplitRatio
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
        case .invalidSplitRatio:
            return "A stock split contains an invalid ratio."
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
    let endingQuantity: Decimal
    let endingCostBasisGBP: Decimal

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
        asOf date: Date? = nil,
        in context: NSManagedObjectContext
    ) throws -> RealisedGainLossSummary {

        guard let portfolioID = portfolio.id,
              let stockID = stock.id else {
            throw RealisedGainLossError.missingIdentity
        }

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.fetchLimit = 1
        holdingRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@",
            portfolio,
            stock
        )
        let holding = try context.fetch(holdingRequest).first
        let openingDate = holding?.openingBalanceDate
        let storedOpeningQuantity = holding?.openingBalanceQuantityDecimal ?? .zero
        let openingIsInRange = date.map { asOfDate in
            guard let openingDate else { return false }
            return openingDate < UTCDateBoundary.endExclusive(for: asOfDate)
        } ?? true
        let hasOpeningBalance = holding?.needsOpeningBalanceDateReview == false
            && storedOpeningQuantity > .zero
            && openingDate != nil
            && openingIsInRange
        let openingQuantity = hasOpeningBalance ? storedOpeningQuantity : .zero
        let openingCostBasis = hasOpeningBalance
            ? (holding?.openingBalanceCostBasisGBPDecimal ?? .zero)
            : .zero

        let request = NSFetchRequest<TradeTransaction>(
            entityName: "TradeTransaction"
        )
        var tradePredicates = [
            NSPredicate(format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                        portfolio, stock, TransactionStatus.completed.rawValue)
        ]
        if hasOpeningBalance, let openingDate {
            tradePredicates.append(
                NSPredicate(format: "executedAt >= %@", openingDate as NSDate)
            )
        }
        if let date {
            tradePredicates.append(
                NSPredicate(
                    format: "executedAt < %@",
                    UTCDateBoundary.endExclusive(for: date) as NSDate
                )
            )
        }
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: tradePredicates)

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

        let splitRequest = NSFetchRequest<StockSplitEvent>(
            entityName: "StockSplitEvent"
        )
        var splitPredicates = [
            NSPredicate(format: "stock == %@", stock)
        ]
        if hasOpeningBalance, let openingDate {
            splitPredicates.append(
                NSPredicate(
                    format: "effectiveDate >= %@",
                    UTCDateBoundary.endExclusive(for: openingDate) as NSDate
                )
            )
        }
        if let date {
            splitPredicates.append(
                NSPredicate(
                    format: "effectiveDate < %@",
                    UTCDateBoundary.endExclusive(for: date) as NSDate
                )
            )
        }
        splitRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: splitPredicates)
        let splits = try context.fetch(splitRequest)

        enum HistoryEvent {
            case split(StockSplitEvent)
            case trade(TradeTransaction)

            var date: Date {
                switch self {
                case .split(let event):
                    return event.effectiveDate ?? .distantPast
                case .trade(let transaction):
                    return transaction.executedAt ?? .distantPast
                }
            }

            var sameDateRank: Int {
                switch self {
                case .split:
                    return 0
                case .trade(let transaction):
                    return transaction.sameDateReplayRank
                }
            }

            var stableID: String {
                switch self {
                case .split(let event):
                    return event.objectID.uriRepresentation().absoluteString
                case .trade(let transaction):
                    return transaction.objectID.uriRepresentation().absoluteString
                }
            }
        }

        let historyEvents = splits.map { HistoryEvent.split($0) }
            + transactions.map { HistoryEvent.trade($0) }
        let orderedEvents = historyEvents.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.sameDateRank != rhs.sameDateRank {
                return lhs.sameDateRank < rhs.sameDateRank
            }
            return lhs.stableID < rhs.stableID
        }

        var heldQuantity = openingQuantity
        var totalCostBasisGBP = openingCostBasis
        var sales: [RealisedSaleResult] = []

        for event in orderedEvents {
            if case .split(let split) = event {
                let numerator = (split.numerator ?? .zero).decimalValue
                let denominator = (split.denominator ?? .zero).decimalValue
                guard numerator > .zero, denominator > .zero else {
                    throw RealisedGainLossError.invalidSplitRatio
                }
                heldQuantity *= numerator / denominator
                continue
            }

            guard case .trade(let transaction) = event else { continue }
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

            guard let rawTradeType = transaction.tradeTypeRawValue,
                  let tradeType = TradeType(rawValue: rawTradeType) else {
                throw RealisedGainLossError.invalidTransaction(
                    transactionID: transactionID
                )
            }

            switch tradeType {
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
            sales: sales,
            endingQuantity: heldQuantity,
            endingCostBasisGBP: totalCostBasisGBP
        )
    }
}
