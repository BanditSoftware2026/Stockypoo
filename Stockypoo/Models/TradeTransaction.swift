import Foundation
import CoreData

@objc(TradeTransaction)
final class TradeTransaction: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var portfolioID: UUID
    @NSManaged var stockID: UUID
    @NSManaged var tradeTypeRawValue: String
    @NSManaged var quantity: NSDecimalNumber
    @NSManaged var pricePerShare: NSDecimalNumber
    @NSManaged var tradeCurrencyCode: String
    @NSManaged var exchangeRateToGBP: NSDecimalNumber
    @NSManaged var grossValueGBP: NSDecimalNumber
    @NSManaged var banditFeeGBP: NSDecimalNumber
    // Negative for a buy; positive for a sell. Includes the Bandit Bank fee.
    @NSManaged var cashChangeGBP: NSDecimalNumber
    @NSManaged var statusRawValue: String
    @NSManaged var executedAt: Date
    @NSManaged var marketPriceAsOf: Date

    convenience init(
        context: NSManagedObjectContext,
        portfolioID: UUID,
        stockID: UUID,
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

        self.id = UUID()
        self.portfolioID = portfolioID
        self.stockID = stockID
        self.tradeTypeRawValue = tradeType.rawValue
        self.quantity = NSDecimalNumber(decimal: quantity)
        self.pricePerShare = NSDecimalNumber(decimal: pricePerShare)
        self.tradeCurrencyCode = tradeCurrencyCode
        self.exchangeRateToGBP = NSDecimalNumber(decimal: exchangeRateToGBP)
        self.grossValueGBP = NSDecimalNumber(decimal: grossValueGBP)
        self.banditFeeGBP = NSDecimalNumber(decimal: banditFeeGBP)

        let cashChange = tradeType == .buy
            ? -(grossValueGBP + banditFeeGBP)
            : grossValueGBP - banditFeeGBP

        self.cashChangeGBP = NSDecimalNumber(decimal: cashChange)
        self.statusRawValue = TransactionStatus.completed.rawValue
        self.executedAt = executedAt
        self.marketPriceAsOf = marketPriceAsOf
    }

    var tradeType: TradeType {
        get { TradeType(rawValue: tradeTypeRawValue) ?? .buy }
        set { tradeTypeRawValue = newValue.rawValue }
    }

    var status: TransactionStatus {
        get { TransactionStatus(rawValue: statusRawValue) ?? .completed }
        set { statusRawValue = newValue.rawValue }
    }
}