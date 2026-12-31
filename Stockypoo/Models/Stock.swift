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
        manualSector: String? = nil,
        providerInstrumentID: String = "",
        assetType: AssetType = .stock,
        isWatchlisted: Bool = false,
        marketCode: String? = nil
    ) {
        self.init(context: context)
        id = UUID()
        self.symbol = symbol
        self.companyName = companyName
        self.exchangeCode = exchangeCode
        self.countryCode = countryCode
        self.currencyCode = currencyCode
        self.manualSector = manualSector
        self.providerInstrumentID = providerInstrumentID
        assetTypeRawValue = assetType.rawValue
        isActive = true
        self.marketCode = marketCode
        self.isWatchlisted = isWatchlisted
    }

    var assetType: AssetType {
        get { AssetType(rawValue: assetTypeRawValue ?? "stock") ?? .stock }
        set { assetTypeRawValue = newValue.rawValue }
    }

    /// Defines the currency and display unit used when entering a manual dividend.
    var manualDividendDefinition: StockDividendDefinition {
        let quotedCurrency = MarketDataCurrencyCode.normalized(
            currencyCode ?? CurrencyCode.usd
        )
        if MarketDataCurrencyCode.isPence(currencyCode ?? "") {
            return StockDividendDefinition(
                currencyCode: CurrencyCode.gbx,
                amountUnitLabel: "Pence per share",
                confirmationUnit: "p"
            )
        }
        return StockDividendDefinition(
            currencyCode: quotedCurrency,
            amountUnitLabel: "\(quotedCurrency) per share",
            confirmationUnit: quotedCurrency
        )
    }
}

/// Currency and display conventions for manually entered dividends.
struct StockDividendDefinition {
    let currencyCode: String
    let amountUnitLabel: String
    let confirmationUnit: String
}
