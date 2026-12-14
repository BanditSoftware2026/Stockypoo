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
        isArchived = false
    }

    var availableCashGBP: Decimal {
        (cashBalanceGBP ?? .zero).decimalValue
            - (taxReserveGBP ?? .zero).decimalValue
    }

    func makeActive(in context: NSManagedObjectContext) throws {
        guard !isArchived else { return }

        let request = NSFetchRequest<Portfolio>(entityName: "Portfolio")
        let portfolios = try context.fetch(request)

        for item in portfolios {
            item.isActive = !item.isArchived && item.objectID == objectID
        }
    }

    /// Archives this portfolio without deleting any financial records.
    /// If it was active, the most recently created available portfolio becomes active.
    func archive(in context: NSManagedObjectContext) throws {
        guard !isArchived else { return }

        let wasActive = isActive
        isArchived = true
        isActive = false

        guard wasActive else { return }

        let request = NSFetchRequest<Portfolio>(entityName: "Portfolio")
        request.predicate = NSPredicate(format: "isArchived == NO")
        request.sortDescriptors = [
            NSSortDescriptor(key: "createdAt", ascending: false)
        ]

        let availablePortfolios = try context.fetch(request)
        let nextActive = availablePortfolios.first

        for item in availablePortfolios {
            item.isActive = item.objectID == nextActive?.objectID
        }
    }

    /// Restores an archived portfolio and makes it the active portfolio.
    func restoreFromArchive(in context: NSManagedObjectContext) throws {
        guard isArchived else { return }

        isArchived = false
        try makeActive(in: context)
    }
}
