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
        taxPaidGBP = NSDecimalNumber.zero
        baseCurrencyCode = CurrencyCode.gbp
        isArchived = false
    }

    var availableCashGBP: Decimal {
        (cashBalanceGBP ?? .zero).decimalValue
    }

    /// Refreshes the reporting total of tax already deducted from portfolio cash.
    /// Dividend withholding is included because it is deducted before net cash is credited.
    func refreshTaxPaidTotal(in context: NSManagedObjectContext) throws {
        let taxRequest: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
        taxRequest.predicate = NSPredicate(format: "portfolio == %@", self)
        let capitalGainsTax = try context.fetch(taxRequest)
            .filter { $0.eventType == .capitalGain }
            .reduce(Decimal.zero) {
                $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
            }

        let dividendRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        dividendRequest.predicate = NSPredicate(format: "portfolio == %@", self)
        let dividendTax = try context.fetch(dividendRequest).reduce(Decimal.zero) {
            $0
                + (($1.withholdingTaxGBP ?? .zero).decimalValue)
                + (($1.estimatedDividendTaxGBP ?? .zero).decimalValue)
        }

        taxPaidGBP = NSDecimalNumber(decimal: capitalGainsTax + dividendTax)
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
