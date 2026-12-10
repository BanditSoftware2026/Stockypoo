import Foundation
import CoreData

@objc(BanditBankEntry)
final class BanditBankEntry: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var transactionID: UUID
    @NSManaged var portfolioID: UUID
    @NSManaged var transactionValueGBP: NSDecimalNumber
    @NSManaged var feeRate: NSDecimalNumber
    @NSManaged var feeAmountGBP: NSDecimalNumber
    @NSManaged var createdAt: Date

    convenience init(
        context: NSManagedObjectContext,
        transactionID: UUID,
        portfolioID: UUID,
        transactionValueGBP: Decimal,
        feeRate: Decimal = 0.005,
        feeAmountGBP: Decimal
    ) {
        self.init(context: context)

        self.id = UUID()
        self.transactionID = transactionID
        self.portfolioID = portfolioID
        self.transactionValueGBP = NSDecimalNumber(decimal: transactionValueGBP)
        self.feeRate = NSDecimalNumber(decimal: feeRate)
        self.feeAmountGBP = NSDecimalNumber(decimal: feeAmountGBP)
        self.createdAt = Date()
    }
}