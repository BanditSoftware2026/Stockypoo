import Foundation
import CoreData

// Core Data generates the BanditBankEntry NSManagedObject subclass.
extension BanditBankEntry {

    convenience init(
        context: NSManagedObjectContext,
        transactionID: UUID,
        portfolio: Portfolio,
        transactionValueGBP: Decimal,
        feeRate: Decimal = 0.005,
        feeAmountGBP: Decimal,
        transaction: TradeTransaction? = nil
    ) {
        self.init(context: context)

        id = UUID()
        self.transactionID = transactionID
        self.portfolio = portfolio
        self.transaction = transaction
        self.transactionValueGBP = NSDecimalNumber(decimal: transactionValueGBP)
        self.feeRate = NSDecimalNumber(decimal: feeRate)
        self.feeAmountGBP = NSDecimalNumber(decimal: feeAmountGBP)
        createdAt = Date()
    }
}