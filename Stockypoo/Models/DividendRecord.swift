import Foundation
import CoreData

@objc(DividendRecord)
final class DividendRecord: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var portfolioID: UUID
    @NSManaged var stockID: UUID
    @NSManaged var sharesHeld: NSDecimalNumber
    @NSManaged var grossAmountGBP: NSDecimalNumber
    @NSManaged var withholdingTaxGBP: NSDecimalNumber
    @NSManaged var estimatedDividendTaxGBP: NSDecimalNumber
    @NSManaged var netAmountGBP: NSDecimalNumber
    @NSManaged var paymentDate: Date

    convenience init(
        context: NSManagedObjectContext,
        portfolioID: UUID,
        stockID: UUID,
        sharesHeld: Decimal,
        grossAmountGBP: Decimal,
        withholdingTaxGBP: Decimal = 0,
        estimatedDividendTaxGBP: Decimal = 0,
        paymentDate: Date = Date()
    ) {
        self.init(context: context)

        self.id = UUID()
        self.portfolioID = portfolioID
        self.stockID = stockID
        self.sharesHeld = NSDecimalNumber(decimal: sharesHeld)
        self.grossAmountGBP = NSDecimalNumber(decimal: grossAmountGBP)
        self.withholdingTaxGBP = NSDecimalNumber(decimal: withholdingTaxGBP)
        self.estimatedDividendTaxGBP = NSDecimalNumber(decimal: estimatedDividendTaxGBP)

        let netAmount = grossAmountGBP
            - withholdingTaxGBP
            - estimatedDividendTaxGBP

        self.netAmountGBP = NSDecimalNumber(decimal: netAmount)
        self.paymentDate = paymentDate
    }
}