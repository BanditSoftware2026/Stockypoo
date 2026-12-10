import Foundation
import CoreData

@objc(Holding)
final class Holding: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var portfolioID: UUID
    @NSManaged var stockID: UUID
    @NSManaged var quantity: NSDecimalNumber
    @NSManaged var averageCostPerShareGBP: NSDecimalNumber
    @NSManaged var totalCostBasisGBP: NSDecimalNumber
    @NSManaged var updatedAt: Date

    convenience init(
        context: NSManagedObjectContext,
        portfolioID: UUID,
        stockID: UUID,
        quantity: Decimal = 0,
        averageCostPerShareGBP: Decimal = 0
    ) {
        self.init(context: context)
        self.id = UUID()
        self.portfolioID = portfolioID
        self.stockID = stockID
        self.quantity = NSDecimalNumber(decimal: quantity)
        self.averageCostPerShareGBP = NSDecimalNumber(decimal: averageCostPerShareGBP)
        self.totalCostBasisGBP = NSDecimalNumber(decimal: quantity * averageCostPerShareGBP)
        self.updatedAt = Date()
    }
}