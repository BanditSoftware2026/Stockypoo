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

    func testProfileSymbolMatchesCanadianSuffixButKeepsShareClasses() {
        let series = [
            CompanyProfileSeries(symbol: "ACQ.TO", name: "AutoCanada Inc.", country: "CA"),
            CompanyProfileSeries(symbol: "BRK.B", name: "Berkshire Hathaway Inc.", country: "US")
        ]

        let autoCanada = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "ACQ", countryCode: "CA", companyName: "AutoCanada Inc"
        )
        let berkshireA = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "BRK.A", countryCode: "US", companyName: "Berkshire Hathaway Inc."
        )

        XCTAssertEqual(autoCanada, "ACQ.TO")
        XCTAssertNil(berkshireA)
    }

    func testShortEuropeanTickersDoNotMatchUnrelatedCompanies() {
        let series = [
            CompanyProfileSeries(symbol: "MC", name: "Moelis & Company", country: "US"),
            CompanyProfileSeries(symbol: "OR", name: "OR Royalties Inc.", country: "CA"),
            CompanyProfileSeries(symbol: "OR", name: "L'Oréal S.A.", country: "FR")
        ]

        let lvmh = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "MC", countryCode: "", companyName: "LVMH Moët Hennessy Louis Vuitton SE"
        )
        let loreal = LondonStrategicEdgeProvider.profileSymbol(
            in: series, symbol: "OR", countryCode: "", companyName: "L'Oréal S.A."
        )

        XCTAssertNil(lvmh)
        XCTAssertEqual(loreal, "OR")
        XCTAssertEqual(series.first { $0.name == "L'Oréal S.A." }?.country, "FR")
    }

    func testParserReadsNullIndustry() throws {
        let csv = "symbol,company_name,sector,industry\nLLOY.L,Lloyds Banking Group plc,Financial Services,\\N\n"

        let profile = try LondonStrategicEdgeProvider.parseCompanyProfileCSV(csv)

        XCTAssertEqual(profile?.sector, "Financial Services")
        XCTAssertNil(profile?.industry)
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
