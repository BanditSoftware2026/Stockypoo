import CoreData
import Foundation

/// Owns the Core Data stack used by Stockypoo.
final class PersistenceController {

    static let shared = PersistenceController()

    let container: NSPersistentContainer

    private init(inMemory: Bool = false) {
        let model = Self.makeManagedObjectModel()
        container = NSPersistentContainer(name: "Stockypoo", managedObjectModel: model)

        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
        }

        container.loadPersistentStores { _, error in
            guard let error = error else { return }
            fatalError("Unable to load Stockypoo Core Data store: \(error)")
        }

        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.shouldDeleteInaccessibleFaults = true
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    /// Saves the view context when it contains changes.
    func save() throws {
        let context = container.viewContext
        guard context.hasChanges else { return }
        try context.save()
    }

    /// Builds the Core Data schema in code, so no .xcdatamodeld editor is required.
    private static func makeManagedObjectModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()

        model.entities = [
            entity("Portfolio", class: Portfolio.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("name", .stringAttributeType, defaultValue: ""),
                attribute("notes", .stringAttributeType, defaultValue: ""),
                attribute("createdAt", .dateAttributeType),
                attribute("startingCapitalGBP", .decimalAttributeType, defaultValue: NSDecimalNumber(value: 100_000)),
                attribute("cashBalanceGBP", .decimalAttributeType, defaultValue: NSDecimalNumber(value: 100_000)),
                attribute("taxReserveGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("baseCurrencyCode", .stringAttributeType, defaultValue: "GBP"),
                attribute("isActive", .booleanAttributeType, defaultValue: true)
            ]),
            entity("Stock", class: Stock.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("symbol", .stringAttributeType, defaultValue: ""),
                attribute("companyName", .stringAttributeType, defaultValue: ""),
                attribute("exchangeCode", .stringAttributeType, defaultValue: ""),
                attribute("countryCode", .stringAttributeType, defaultValue: ""),
                attribute("currencyCode", .stringAttributeType, defaultValue: "USD"),
                attribute("providerInstrumentID", .stringAttributeType, defaultValue: ""),
                attribute("assetTypeRawValue", .stringAttributeType, defaultValue: "stock"),
                attribute("isActive", .booleanAttributeType, defaultValue: true)
            ]),
            entity("Holding", class: Holding.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("portfolioID", .UUIDAttributeType),
                attribute("stockID", .UUIDAttributeType),
                attribute("quantity", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("averageCostPerShareGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("totalCostBasisGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("updatedAt", .dateAttributeType)
            ]),
            entity("TradeTransaction", class: TradeTransaction.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("portfolioID", .UUIDAttributeType),
                attribute("stockID", .UUIDAttributeType),
                attribute("tradeTypeRawValue", .stringAttributeType, defaultValue: "buy"),
                attribute("quantity", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("pricePerShare", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("tradeCurrencyCode", .stringAttributeType, defaultValue: "USD"),
                attribute("exchangeRateToGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.one),
                attribute("grossValueGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("banditFeeGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("cashChangeGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("statusRawValue", .stringAttributeType, defaultValue: "completed"),
                attribute("executedAt", .dateAttributeType),
                attribute("marketPriceAsOf", .dateAttributeType)
            ]),
            entity("BanditBankEntry", class: BanditBankEntry.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("transactionID", .UUIDAttributeType),
                attribute("portfolioID", .UUIDAttributeType),
                attribute("transactionValueGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("feeRate", .decimalAttributeType, defaultValue: NSDecimalNumber(string: "0.005")!),
                attribute("feeAmountGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("createdAt", .dateAttributeType)
            ]),
            entity("TaxTransaction", class: TaxTransaction.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("portfolioID", .UUIDAttributeType),
                attribute("relatedTransactionID", .UUIDAttributeType, isOptional: true),
                attribute("eventTypeRawValue", .stringAttributeType, defaultValue: "capitalGain"),
                attribute("taxableAmountGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("estimatedTaxGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("taxYear", .stringAttributeType, defaultValue: ""),
                attribute("taxRulesVersion", .stringAttributeType, defaultValue: ""),
                attribute("createdAt", .dateAttributeType)
            ]),
            entity("DividendRecord", class: DividendRecord.self, attributes: [
                attribute("id", .UUIDAttributeType),
                attribute("portfolioID", .UUIDAttributeType),
                attribute("stockID", .UUIDAttributeType),
                attribute("sharesHeld", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("grossAmountGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("withholdingTaxGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("estimatedDividendTaxGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("netAmountGBP", .decimalAttributeType, defaultValue: NSDecimalNumber.zero),
                attribute("paymentDate", .dateAttributeType)
            ])
        ]

        return model
    }

    private static func entity(
        _ name: String,
        class managedObjectClass: NSManagedObject.Type,
        attributes: [NSAttributeDescription]
    ) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = NSStringFromClass(managedObjectClass)
        entity.properties = attributes
        return entity
    }

    private static func attribute(
        _ name: String,
        _ type: NSAttributeType,
        defaultValue: Any? = nil,
        isOptional: Bool = false
    ) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.defaultValue = defaultValue
        attribute.isOptional = isOptional
        return attribute
    }
}