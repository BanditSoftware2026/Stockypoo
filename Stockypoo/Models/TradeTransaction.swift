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
