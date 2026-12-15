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
        self.startDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
        self.startingCapitalGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        cashBalanceGBP = NSDecimalNumber(decimal: startingCapitalGBP)
        taxReserveGBP = NSDecimalNumber.zero
        baseCurrencyCode = "GBP"
        isArchived = false
    }

    var availableCashGBP: Decimal {
        (cashBalanceGBP ?? .zero).decimalValue
            - (taxReserveGBP ?? .zero).decimalValue
    }

    /// Archives this portfolio without deleting any financial records.
    func archive() {
        isArchived = true
    }

    /// Restores an archived portfolio.
    func restoreFromArchive() {
        isArchived = false
    }
}
