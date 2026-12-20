import Foundation
import CoreData

// Core Data generates the Stock NSManagedObject subclass from
// Stockypoo.xcdatamodeld. This extension contains app-specific behaviour.
extension Stock {

    convenience init(
        context: NSManagedObjectContext,
        symbol: String,
        companyName: String,
        exchangeCode: String,
        countryCode: String,
        currencyCode: String,
        sectorCategory: String? = nil,
        providerInstrumentID: String = "",
        assetType: AssetType = .stock,
        isWatchlisted: Bool = false
    ) {
        self.init(context: context)
        id = UUID()
        self.symbol = symbol
        self.companyName = companyName
        self.exchangeCode = exchangeCode
        self.countryCode = countryCode
        self.currencyCode = currencyCode
        self.setValue(sectorCategory, forKey: "sectorCategory")
        self.providerInstrumentID = providerInstrumentID
        assetTypeRawValue = assetType.rawValue
        isActive = true
        self.isWatchlisted = isWatchlisted
    }

    var assetType: AssetType {
        get { AssetType(rawValue: assetTypeRawValue ?? "stock") ?? .stock }
        set { assetTypeRawValue = newValue.rawValue }
    }
}
