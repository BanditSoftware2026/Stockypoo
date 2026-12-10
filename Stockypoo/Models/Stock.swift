import Foundation
import CoreData

@objc(Stock)
final class Stock: NSManagedObject {

    @NSManaged var id: UUID
    @NSManaged var symbol: String
    @NSManaged var companyName: String
    @NSManaged var exchangeCode: String
    @NSManaged var countryCode: String
    @NSManaged var currencyCode: String
    @NSManaged var providerInstrumentID: String
    @NSManaged var assetTypeRawValue: String
    @NSManaged var isActive: Bool

    convenience init(
        context: NSManagedObjectContext,
        symbol: String,
        companyName: String,
        exchangeCode: String,
        countryCode: String,
        currencyCode: String,
        providerInstrumentID: String = "",
        assetType: AssetType = .stock
    ) {
        self.init(context: context)
        self.id = UUID()
        self.symbol = symbol
        self.companyName = companyName
        self.exchangeCode = exchangeCode
        self.countryCode = countryCode
        self.currencyCode = currencyCode
        self.providerInstrumentID = providerInstrumentID
        self.assetTypeRawValue = assetType.rawValue
        self.isActive = true
    }

    var assetType: AssetType {
        get { AssetType(rawValue: assetTypeRawValue) ?? .stock }
        set { assetTypeRawValue = newValue.rawValue }
    }
}