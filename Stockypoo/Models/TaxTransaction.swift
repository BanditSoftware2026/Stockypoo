import Foundation
import CoreData

@objc(TaxTransaction)
final class TaxTransaction: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var portfolioID: UUID
    @NSManaged var relatedTransactionID: UUID?
    @NSManaged var eventTypeRawValue: String
    // For capital gains this is the taxable gain, not the sale proceeds.
    // For dividends this is the dividend amount considered by the tax rules.
    @NSManaged var taxableAmountGBP: NSDecimalNumber
    @NSManaged var estimatedTaxGBP: NSDecimalNumber
    @NSManaged var taxYear: String
    @NSManaged var taxRulesVersion: String
    @NSManaged var createdAt: Date

    convenience init(
        context: NSManagedObjectContext,
        portfolioID: UUID,
        relatedTransactionID: UUID? = nil,
        eventType: TaxEventType,
        taxableAmountGBP: Decimal,
        estimatedTaxGBP: Decimal,
        taxYear: String,
        taxRulesVersion: String = ""
    ) {
        self.init(context: context)
        self.id = UUID()
        self.portfolioID = portfolioID
        self.relatedTransactionID = relatedTransactionID
        self.eventTypeRawValue = eventType.rawValue
        self.taxableAmountGBP = NSDecimalNumber(decimal: taxableAmountGBP)
        self.estimatedTaxGBP = NSDecimalNumber(decimal: estimatedTaxGBP)
        self.taxYear = taxYear
        self.taxRulesVersion = taxRulesVersion
        self.createdAt = Date()
    }

    var eventType: TaxEventType {
        get { TaxEventType(rawValue: eventTypeRawValue) ?? .capitalGain }
        set { eventTypeRawValue = newValue.rawValue }
    }
}