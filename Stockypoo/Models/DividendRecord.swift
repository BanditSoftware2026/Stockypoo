import Foundation
import CoreData

/// Managed-object class for a simulated dividend payment.
@objc(DividendRecord)
class DividendRecord: NSManagedObject {
    @NSManaged var id: UUID?
    @NSManaged var sharesHeld: NSDecimalNumber?
    @NSManaged var grossAmountGBP: NSDecimalNumber?
    @NSManaged var withholdingTaxGBP: NSDecimalNumber?
    @NSManaged var estimatedDividendTaxGBP: NSDecimalNumber?
    @NSManaged var netAmountGBP: NSDecimalNumber?
    @NSManaged var paymentDate: Date?
    @NSManaged var portfolio: Portfolio?
    @NSManaged var stock: Stock?
}

extension DividendRecord {

    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        sharesHeld: Decimal,
        grossAmountGBP: Decimal,
        withholdingTaxGBP: Decimal = 0,
        estimatedDividendTaxGBP: Decimal = 0,
        paymentDate: Date = Date()
    ) {
        self.init(context: context)

        id = UUID()
        self.portfolio = portfolio
        self.stock = stock
        self.sharesHeld = NSDecimalNumber(decimal: sharesHeld)
        self.grossAmountGBP = NSDecimalNumber(decimal: grossAmountGBP)
        self.withholdingTaxGBP = NSDecimalNumber(decimal: withholdingTaxGBP)
        self.estimatedDividendTaxGBP = NSDecimalNumber(decimal: estimatedDividendTaxGBP)

        let netAmount = grossAmountGBP
            - withholdingTaxGBP
            - estimatedDividendTaxGBP

        netAmountGBP = NSDecimalNumber(decimal: netAmount)
        self.paymentDate = paymentDate
    }
}
