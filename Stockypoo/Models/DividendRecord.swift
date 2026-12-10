import Foundation
import CoreData

// Core Data generates the DividendRecord NSManagedObject subclass.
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