import Foundation
import CoreData

// Core Data generates the Portfolio NSManagedObject subclass from
// Stockypoo.xcdatamodeld. This extension contains app-specific behaviour.
extension Portfolio {

    convenience init(
        context: NSManagedObjectContext,
        name: String,
        notes: String = "",
        startingCapitalGBP: Decimal = 100_000,
        startDate: Date = Date()
    ) {
        self.init(context: context)
        id = UUID()
        self.name = name
        self.notes = notes
        createdAt = Date()
        self.startDate = startDate
        self.startingCapitalGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        cashBalanceGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        taxReserveGBP = NSDecimalNumber.zero
        baseCurrencyCode = "GBP"
        isActive = true
    }

    var availableCashGBP: Decimal {
        (cashBalanceGBP ?? .zero).decimalValue
            - (taxReserveGBP ?? .zero).decimalValue
    }

    func makeActive(in context: NSManagedObjectContext) throws {
        let request = NSFetchRequest<Portfolio>(entityName: "Portfolio")
        let portfolios = try context.fetch(request)

        for item in portfolios {
            item.isActive = item.objectID == objectID
        }
    }
}
