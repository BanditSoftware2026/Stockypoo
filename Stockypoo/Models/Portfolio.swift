import Foundation
import CoreData

@objc(Portfolio)
final class Portfolio: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var name: String
    @NSManaged var notes: String
    @NSManaged var createdAt: Date
    @NSManaged var startingCapitalGBP: NSDecimalNumber
    @NSManaged var cashBalanceGBP: NSDecimalNumber
    @NSManaged var taxReserveGBP: NSDecimalNumber
    @NSManaged var baseCurrencyCode: String
    @NSManaged var isActive: Bool

    convenience init(
        context: NSManagedObjectContext,
        name: String,
        notes: String = "",
        startingCapitalGBP: Decimal = 100_000
    ) {
        self.init(context: context)
        self.id = UUID()
        self.name = name
        self.notes = notes
        self.createdAt = Date()
        self.startingCapitalGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        self.cashBalanceGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        self.taxReserveGBP = NSDecimalNumber.zero
        self.baseCurrencyCode = "GBP"
        self.isActive = true
    }

    var availableCashGBP: Decimal {
        cashBalanceGBP.decimalValue - taxReserveGBP.decimalValue
    }
}