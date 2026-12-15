import Foundation
import CoreData

// Core Data generates the TradeTransaction NSManagedObject subclass.
extension TradeTransaction {

    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        tradeType: TradeType,
        quantity: Decimal,
        pricePerShare: Decimal,
        tradeCurrencyCode: String,
        exchangeRateToGBP: Decimal,
        banditFeeGBP: Decimal = 0,
        executedAt: Date = Date(),
        marketPriceAsOf: Date = Date()
    ) {
        self.init(context: context)

        let grossValueGBP = quantity * pricePerShare * exchangeRateToGBP

        id = UUID()
        self.portfolio = portfolio
        self.stock = stock
        tradeTypeRawValue = tradeType.rawValue
        self.quantity = NSDecimalNumber(decimal: quantity)
        self.pricePerShare = NSDecimalNumber(decimal: pricePerShare)
        self.tradeCurrencyCode = tradeCurrencyCode
        self.exchangeRateToGBP = NSDecimalNumber(decimal: exchangeRateToGBP)
        self.grossValueGBP = NSDecimalNumber(decimal: grossValueGBP)
        self.banditFeeGBP = NSDecimalNumber(decimal: banditFeeGBP)

        let cashChange = tradeType == .buy
            ? -(grossValueGBP + banditFeeGBP)
            : grossValueGBP - banditFeeGBP

        cashChangeGBP = NSDecimalNumber(decimal: cashChange)
        statusRawValue = TransactionStatus.completed.rawValue
        self.executedAt = executedAt
        self.marketPriceAsOf = marketPriceAsOf
    }

    var tradeType: TradeType {
        get { TradeType(rawValue: tradeTypeRawValue ?? "buy") ?? .buy }
        set { tradeTypeRawValue = newValue.rawValue }
    }

    var status: TransactionStatus {
        get { TransactionStatus(rawValue: statusRawValue ?? "completed") ?? .completed }
        set { statusRawValue = newValue.rawValue }
    }
}

enum InvestmentShareHistoryError: Error, Equatable {
    case invalidTradeQuantity
    case invalidSplitRatio
    case negativeShareBalance
    case invalidTradeType
}

/// Replays completed trades and stock splits without changing stored transactions.
/// A split effective on a trading date is applied before trades executed that day.
struct InvestmentShareHistory {

    func sharesHeld(
        by portfolio: Portfolio,
        in stock: Stock,
        before date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.fetchLimit = 1
        holdingRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@",
            portfolio,
            stock
        )
        let holding = try context.fetch(holdingRequest).first

        let tradeRequest = NSFetchRequest<TradeTransaction>(
            entityName: "TradeTransaction"
        )
        tradeRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        let allTrades = try context.fetch(tradeRequest)
        let trades = allTrades.filter {
            guard let executedAt = $0.executedAt else { return false }
            return executedAt < date
        }

        let openingDate = holding?.openingBalanceDate
        let storedOpeningQuantity = holding?.openingBalanceQuantity
        let legacyOpeningQuantity = allTrades.isEmpty
            ? (holding?.quantity ?? .zero).decimalValue
            : .zero
        let openingQuantity = (
            storedOpeningQuantity
                ?? (legacyOpeningQuantity > .zero ? legacyOpeningQuantity : nil)
                ?? .zero
        )
        let hasOpeningBalance = holding?.needsOpeningBalanceDateReview == false
            && openingQuantity > .zero
            && openingDate.map { $0 < date } == true

        if trades.isEmpty && !hasOpeningBalance {
            return .zero
        }

        let splitRequest = NSFetchRequest<StockSplitEvent>(
                entityName: "StockSplitEvent"
            )
            splitRequest.predicate = NSPredicate(
                format: "stock == %@ AND effectiveDate >= %@ AND effectiveDate < %@",
                stock,
                openingDayEnd as NSDate,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
            let splits = try context.fetch(splitRequest)
            var quantity = (holding.quantity ?? .zero).decimalValue
            for split in splits {
                let numerator = (split.numerator ?? .zero).decimalValue
                let denominator = (split.denominator ?? .zero).decimalValue
                guard numerator > .zero, denominator > .zero else {
                    throw InvestmentShareHistoryError.invalidSplitRatio
                }
                quantity *= numerator / denominator
            }
            return quantity
        }

        let splitRequest = NSFetchRequest<StockSplitEvent>(
            entityName: "StockSplitEvent"
        )
        var splitPredicates = [
            NSPredicate(
                format: "stock == %@ AND effectiveDate < %@",
                stock,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
        ]
        if hasOpeningBalance, let openingDate {
            splitPredicates.append(
                NSPredicate(
                    format: "effectiveDate >= %@",
                    UTCDateBoundary.endExclusive(for: openingDate) as NSDate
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

            var isSplit: Bool {
                if case .split = self { return true }
                return false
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

        let events = splits.map { HistoryEvent.split($0) }
            + trades.map { HistoryEvent.trade($0) }

        let orderedEvents = events.sorted { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            if lhs.isSplit != rhs.isSplit {
                return lhs.isSplit
            }
            return lhs.stableID < rhs.stableID
        }

        var quantity: Decimal = hasOpeningBalance ? openingQuantity : .zero

        for event in orderedEvents {
            switch event {
            case .split(let split):
                let numerator = (split.numerator ?? .zero).decimalValue
                let denominator = (split.denominator ?? .zero).decimalValue

                guard numerator > .zero, denominator > .zero else {
                    throw InvestmentShareHistoryError.invalidSplitRatio
                }

                quantity *= numerator / denominator

            case .trade(let trade):
                let tradeQuantity = (trade.quantity ?? .zero).decimalValue
                guard tradeQuantity > .zero else {
                    throw InvestmentShareHistoryError.invalidTradeQuantity
                }

                guard let rawTradeType = trade.tradeTypeRawValue,
                      let tradeType = TradeType(rawValue: rawTradeType) else {
                    throw InvestmentShareHistoryError.invalidTradeType
                }

                switch tradeType {
                case .buy:
                    quantity += tradeQuantity
                case .sell:
                    quantity -= tradeQuantity
                }
            }
        }

        guard quantity >= .zero else {
            throw InvestmentShareHistoryError.negativeShareBalance
        }

        return quantity
    }
}

