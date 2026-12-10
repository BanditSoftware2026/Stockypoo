import Foundation
import CoreData

// A Holding links a Portfolio to a Stock through Core Data relationships.
extension Holding {

    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        quantity: Decimal = 0,
        averageCostPerShareGBP: Decimal = 0
    ) {
        self.init(context: context)
        id = UUID()
        self.portfolio = portfolio
        self.stock = stock
        self.quantity = NSDecimalNumber(decimal: quantity)
        self.averageCostPerShareGBP = NSDecimalNumber(decimal: averageCostPerShareGBP)
        totalCostBasisGBP = NSDecimalNumber(decimal: quantity * averageCostPerShareGBP)
        updatedAt = Date()
    }
}