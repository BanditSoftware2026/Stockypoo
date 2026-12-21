import XCTest
import CoreData
@testable import Stockypoo

@MainActor
final class StockClassificationTests: XCTestCase {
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
        let provider = StubProvider(profile: CompanyProfileClassification(sector: "Financial Services", industry: nil, providerUpdatedAt: nil))
        let found = try await StockClassificationService(context: context).refresh(stock, using: provider)
        XCTAssertTrue(found)
        XCTAssertEqual(stock.providerSector, "Financial Services")
        XCTAssertEqual(stock.providerIndustry, "Banks")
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

    func testParserReadsNullIndustryAndRejectsOtherCompany() throws {
        let csv = "symbol,name,sector,industry\nLLOY,Lloyds Banking Group plc,Financial Services,\\N\n"
        let profile = try LondonStrategicEdgeProvider.parseCompanyProfileCSV(csv, matchingName: "Lloyds Banking Group")
        let other = try LondonStrategicEdgeProvider.parseCompanyProfileCSV(csv, matchingName: "Barclays PLC")
        XCTAssertEqual(profile?.sector, "Financial Services")
        XCTAssertNil(profile?.industry)
        XCTAssertNil(other)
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
