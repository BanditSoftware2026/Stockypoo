import XCTest
import CoreData
@testable import Stockypoo

@MainActor
final class StockClassificationTests: XCTestCase {
    func testStandardSectorsComeFromCanonicalTaxonomy() {
        XCTAssertEqual(
            StockClassification.standardSectors,
            StockClassificationSector.allCases.map(\.rawValue)
        )
    }

    func testStandardIndustriesAreGroupedBySector() {
        XCTAssertEqual(StockClassification.standardIndustries(for: "Technology"), ["Technology"])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Healthcare"), ["Health Care"])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Financials"), ["Banks", "Financial Services", "Insurance"])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Consumer Discretionary"), [
            "Automobiles and Parts", "Consumer Products and Services", "Media", "Retail", "Travel and Leisure"
        ])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Consumer Staples"), [
            "Food, Beverage and Tobacco", "Personal Care", "Drug and Grocery Stores"
        ])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Industrials"), [
            "Construction and Materials", "Industrial Goods and Services"
        ])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Basic Materials"), ["Basic Resources", "Chemicals"])
        XCTAssertEqual(StockClassification.standardIndustries(for: "Utilities"), ["Utilities"])
        XCTAssertTrue(StockClassification.standardIndustries(for: "Unknown").isEmpty)
        XCTAssertEqual(StockClassification.standardIndustries(for: " healthcare "), ["Health Care"])
    }

    func testManualValueOverridesPerField() {
        let classification = StockClassification(providerSector: "Financial Services", providerIndustry: "Banks", manualSector: "  ", manualIndustry: "Retail Banks")
        XCTAssertEqual(classification.sector, "Financial Services")
        XCTAssertEqual(classification.industry, "Retail Banks")
    }

    func testRefreshKeepsManualEntryAndEarlierProviderValue() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        stock.providerIndustry = "Banks"
        stock.manualSector = "Financials"
        let provider = StubProvider(profile: CompanyProfileClassification(sector: "Financial Services", industry: nil, beta: 0.928, providerUpdatedAt: nil))
        let found = try await StockClassificationService(context: context).refresh(stock, using: provider)
        XCTAssertTrue(found)
        XCTAssertEqual(stock.providerSector, "Financial Services")
        XCTAssertEqual(stock.providerIndustry, "Banks")
        XCTAssertEqual(stock.providerBeta?.doubleValue ?? 0, 0.928, accuracy: 0.000_001)
        XCTAssertEqual(stock.classification.sector, "Financials")
    }

    func testRefreshWithoutProfileChangesNothing() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        stock.providerSector = "Technology"
        let found = try await StockClassificationService(context: context).refresh(stock, using: StubProvider(profile: nil))
        XCTAssertFalse(found)
        XCTAssertEqual(stock.providerSector, "Technology")
        XCTAssertNil(stock.providerClassificationFetchedAt)
    }

    func testParserReadsNullIndustry() throws {
        let csv = "symbol,company_name,sector,industry\nLLOY.L,Lloyds Banking Group plc,Financial Services,\\N\n"

        let profile = try LondonStrategicEdgeProvider.parseCompanyProfileCSV(csv)

        XCTAssertEqual(profile?.sector, "Financial Services")
        XCTAssertNil(profile?.industry)
        XCTAssertNil(profile?.beta)
    }

    func testParserReadsProviderBeta() throws {
        let csv = "symbol,company_name,sector,industry,beta,updated_at\\nLLOY.L,Lloyds Banking Group plc,Financial Services,Banks,0.928,2026-12-20T00:00:00Z\\n"

        let profile = try LondonStrategicEdgeProvider.parseCompanyProfileCSV(csv)

        XCTAssertEqual(profile?.beta ?? 0, 0.928, accuracy: 0.000_001)
    }

    func testProfileSymbolComesFromCatalogue() {
        let series = [
            CompanyProfileSeries(symbol: "LYG", name: "Lloyds Banking Group plc", country: "GB"),
            CompanyProfileSeries(symbol: "LLOY.L", name: "Lloyds Banking Group plc", country: "GB"),
            CompanyProfileSeries(symbol: "SHEL.L", name: "Shell plc", country: "GB"),
            CompanyProfileSeries(symbol: "SHEL", name: "Shell plc", country: "GB")
        ]

        let lloyds = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "LLOY", countryCode: "GB", companyName: "Lloyds Banking Group"
        )
        let shell = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "SHEL", countryCode: "GB", companyName: "Shell plc"
        )
        let missing = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "BARC", countryCode: "GB", companyName: "Barclays"
        )

        XCTAssertEqual(lloyds, "LLOY.L")
        XCTAssertEqual(shell, "SHEL")
        XCTAssertNil(missing)
    }

    func testMigrationMovesV12SectorIntoManualSector() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let oldStore = try loadContainer(model: "StockypooV12", at: url)
        let old = NSEntityDescription.insertNewObject(forEntityName: "Stock", into: oldStore.viewContext)
        old.setValue(UUID(), forKey: "id")
        for key in ["symbol", "companyName", "exchangeCode", "countryCode"] { old.setValue("X", forKey: key) }
        old.setValue("Healthcare", forKey: "sectorCategory")
        try oldStore.viewContext.save()
        for store in oldStore.persistentStoreCoordinator.persistentStores { try oldStore.persistentStoreCoordinator.remove(store) }
        let newStore = try loadContainer(model: "StockypooV13", at: url)
        let stocks = try newStore.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "Stock"))
        XCTAssertEqual(stocks.first?.value(forKey: "manualSector") as? String, "Healthcare")
    }

    func testMigrationAddsOptionalProviderBeta() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let oldStore = try loadContainer(model: "StockypooV13", at: url)
        let old = NSEntityDescription.insertNewObject(forEntityName: "Stock", into: oldStore.viewContext)
        old.setValue(UUID(), forKey: "id")
        old.setValue("LLOY", forKey: "symbol")
        old.setValue("Lloyds Banking Group", forKey: "companyName")
        old.setValue("LSE", forKey: "exchangeCode")
        old.setValue("GB", forKey: "countryCode")
        try oldStore.viewContext.save()
        for store in oldStore.persistentStoreCoordinator.persistentStores {
            try oldStore.persistentStoreCoordinator.remove(store)
        }

        let newStore = try loadContainer(model: "StockypooV14", at: url)
        let stocks = try newStore.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "Stock"))
        XCTAssertEqual(stocks.count, 1)
        XCTAssertNil(stocks.first?.value(forKey: "providerBeta"))
    }

    private func loadContainer(model name: String, at url: URL) throws -> NSPersistentContainer {
        let modelURL = try XCTUnwrap(Bundle(for: PersistenceController.self).url(forResource: name, withExtension: "mom", subdirectory: "Stockypoo.momd"))
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
        model.entities.forEach { $0.managedObjectClassName = NSStringFromClass(NSManagedObject.self) }
        let container = NSPersistentContainer(name: "Stockypoo", managedObjectModel: model)
        container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError { throw loadError }
        return container
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(context: context, symbol: "LLOY", companyName: "Lloyds Banking Group", exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBX")
    }
}

private struct StubProvider: CompanyProfileProvider {
    let identifier = "stub"
    let profile: CompanyProfileClassification?
    func fetchCompanyProfile(symbol: String, countryCode: String, companyName: String) async throws -> CompanyProfileClassification? { profile }
}
