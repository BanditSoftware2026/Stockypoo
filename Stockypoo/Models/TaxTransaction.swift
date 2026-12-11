import Foundation
import CoreData

// Core Data generates the TaxTransaction NSManagedObject subclass.
extension TaxTransaction {

    convenience init(
        context: NSManagedObjectContext,
        portfolio: Portfolio,
        relatedTransaction: TradeTransaction? = nil,
        eventType: TaxEventType,
        taxableAmountGBP: Decimal,
        estimatedTaxGBP: Decimal,
        taxYear: String,
        taxRulesVersion: String = "",
        dividendRecordID: UUID? = nil
    ) {
        self.init(context: context)
        id = UUID()
        self.portfolio = portfolio
        self.relatedTransaction = relatedTransaction
        relatedTransactionID = relatedTransaction?.id
        eventTypeRawValue = eventType.rawValue
        self.taxableAmountGBP = NSDecimalNumber(decimal: taxableAmountGBP)
        self.estimatedTaxGBP = NSDecimalNumber(decimal: estimatedTaxGBP)
        self.taxYear = taxYear
        self.taxRulesVersion = taxRulesVersion
        self.dividendRecordID = dividendRecordID
        createdAt = Date()
    }

    var eventType: TaxEventType {
        get { TaxEventType(rawValue: eventTypeRawValue ?? "capitalGain") ?? .capitalGain }
        set { eventTypeRawValue = newValue.rawValue }
    }
}
