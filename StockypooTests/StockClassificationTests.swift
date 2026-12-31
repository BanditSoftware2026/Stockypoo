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

    func testRefreshUpdatesInstrumentTypeFromProviderProfile() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        XCTAssertEqual(stock.assetType, .stock)

        let profile = CompanyProfileClassification(
            sector: nil,
            industry: nil,
            beta: nil,
            providerUpdatedAt: nil,
            assetType: .etf
        )
        let found = try await StockClassificationService(context: context)
            .refresh(stock, using: StubProvider(profile: profile))

        XCTAssertTrue(found)
        XCTAssertEqual(stock.assetType, .etf)
        XCTAssertEqual(stock.classificationProvider, "stub")
    }

    func testRefreshWithoutProfileRecordsCompletedLookupWithoutChangingClassification() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        stock.providerSector = "Technology"
        let found = try await StockClassificationService(context: context).refresh(stock, using: StubProvider(profile: nil))
        XCTAssertFalse(found)
        XCTAssertEqual(stock.providerSector, "Technology")
        XCTAssertEqual(stock.classificationProvider, "stub")
        XCTAssertNotNil(stock.providerClassificationFetchedAt)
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

    func testDirectLondonProfileLookupTriesExchangeQualifiedSymbolFirst() {
        XCTAssertEqual(
            LondonStrategicEdgeProvider.directProfileLookupSymbols(
                symbol: "VUSA",
                marketCode: LondonStrategicEdgeMarket.ukStocks.rawValue
            ),
            ["VUSA.L"]
        )
        XCTAssertEqual(
            LondonStrategicEdgeProvider.directProfileLookupSymbols(
                symbol: "VUSA.L",
                marketCode: LondonStrategicEdgeMarket.ukStocks.rawValue
            ),
            ["VUSA.L"]
        )
        XCTAssertEqual(
            LondonStrategicEdgeProvider.directProfileLookupSymbols(
                symbol: "AAPL",
                marketCode: LondonStrategicEdgeMarket.usStocks.rawValue
            ),
            ["AAPL"]
        )
        XCTAssertEqual(
            LondonStrategicEdgeProvider.directProfileLookupSymbols(
                symbol: "MC",
                marketCode: LondonStrategicEdgeMarket.euStocks.rawValue
            ),
            []
        )
    }

    func testLondonETFListingMatchesWhenFundDomicileDiffersFromListingCountry() {
        let series = [
            CompanyProfileSeries(
                symbol: "VUSA.L",
                name: "Vanguard S&P 500 UCITS ETF (USD) Distributing",
                country: "IE"
            )
        ]

        XCTAssertEqual(
            LondonStrategicEdgeProvider.profileSymbol(
                in: series,
                symbol: "VUSA",
                countryCode: "GB",
                companyName: "Vanguard S&P 500 UCITS ETF",
                marketCode: LondonStrategicEdgeMarket.ukStocks.rawValue
            ),
            "VUSA.L"
        )
    }

    func testEuropeanListingIsPreferredOverAdrAndCanadianDepositaryRows() {
        let asml = [
            CompanyProfileSeries(symbol: "ASML", name: "ASML Holding N.V.", country: "NL"),
            CompanyProfileSeries(symbol: "ASML.TO", name: "ASML Holding N.V.", country: "NL"),
            CompanyProfileSeries(symbol: "ASML.AS", name: "ASML Holding N.V.", country: "NL"),
            CompanyProfileSeries(symbol: "ASMH", name: "ASML Holding NV ADRhedged", country: "US")
        ]
        let lvmh = [
            CompanyProfileSeries(symbol: "LVMH.TO", name: "LVMH Moët Hennessy - Louis Vuitton, Société Européenne", country: "FR"),
            CompanyProfileSeries(symbol: "MC.PA", name: "LVMH Moët Hennessy - Louis Vuitton, Société Européenne", country: "FR")
        ]
        let euMarket = LondonStrategicEdgeMarket.euStocks.rawValue

        XCTAssertEqual(LondonStrategicEdgeProvider.profileSymbol(
            in: asml, symbol: "ASML", countryCode: "", companyName: "ASML Holding NV", marketCode: euMarket
        ), "ASML.AS")
        XCTAssertEqual(LondonStrategicEdgeProvider.profileSymbol(
            in: lvmh, symbol: "MC", countryCode: "", companyName: "LVMH Moët Hennessy Louis Vuitton SE", marketCode: euMarket
        ), "MC.PA")
    }

    func testEuropeanTickerFallbackMatchesListingWhenProviderNameDiffers() {
        let series = [
            CompanyProfileSeries(symbol: "TIT.MI", name: "TIM S.p.A.", country: "IT")
        ]

        XCTAssertEqual(
            LondonStrategicEdgeProvider.profileSymbol(
                in: series,
                symbol: "TIT",
                countryCode: "IT",
                companyName: "Telecom Italia",
                marketCode: LondonStrategicEdgeMarket.euStocks.rawValue
            ),
            "TIT.MI"
        )
    }

    func testSearchKeepsAccentsButMatchingFoldsThem() {
        XCTAssertEqual(LondonStrategicEdgeProvider.searchWords("L'Oréal S.A."), ["oréal"])
        XCTAssertEqual(LondonStrategicEdgeProvider.searchWords("LVMH Moët Hennessy").prefix(2), ["lvmh", "moët"])
    }

    func testRefreshFillsMissingCountryButKeepsExistingOne() async throws {
        let context = PersistenceController(inMemory: true).container.viewContext
        let blank = Stock(context: context, symbol: "MC", companyName: "LVMH", exchangeCode: "EU",
                          countryCode: "", currencyCode: "EUR")
        let known = Stock(context: context, symbol: "LLOY", companyName: "Lloyds", exchangeCode: "LSE",
                          countryCode: "GB", currencyCode: "GBX")
        let provider = StubProvider(profile: CompanyProfileClassification(
            sector: "Consumer Cyclical", industry: nil, beta: nil,
            providerUpdatedAt: nil, countryCode: "FR"
        ))
        let service = StockClassificationService(context: context)

        try await service.refresh(blank, using: provider)
        try await service.refresh(known, using: provider)

        XCTAssertEqual(blank.countryCode, "FR")
        XCTAssertEqual(known.countryCode, "GB")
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

    func testPreviewParserReadsRowsAndNulls() throws {
        let json = """
        {"dataset":"company_profiles","symbol":"LLOY.L","rows":[{"company_name":"Lloyds Banking Group plc",
        "sector":"Financial Services","industry":null,"beta":0.928,"country":"gb",
        "updated_at":"2026-12-20 05:22:05","market_cap":123}]}
        """

        let profile = try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data(json.utf8))

        XCTAssertEqual(profile?.sector, "Financial Services")
        XCTAssertNil(profile?.industry)
        XCTAssertEqual(profile?.beta ?? 0, 0.928, accuracy: 0.000_001)
        XCTAssertEqual(profile?.countryCode, "GB")
        XCTAssertNotNil(profile?.providerUpdatedAt)
    }

    func testPreviewParserIdentifiesETFAndFundInstrumentTypes() throws {
        let etfJSON = #"{"rows":[{"is_etf":1,"is_fund":0}]}"#
        let fundJSON = #"{"rows":[{"is_etf":0,"is_fund":1}]}"#
        let stockJSON = #"{"rows":[{"is_etf":0,"is_fund":0}]}"#

        XCTAssertEqual(
            try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data(etfJSON.utf8))?.assetType,
            .etf
        )
        XCTAssertEqual(
            try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data(fundJSON.utf8))?.assetType,
            .fund
        )
        XCTAssertEqual(
            try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data(stockJSON.utf8))?.assetType,
            .stock
        )
    }

    func testPreviewParserReturnsNilForNoRowsAndThrowsForBadJSON() throws {
        XCTAssertNil(try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data(#"{"rows":[]}"#.utf8)))
        XCTAssertThrowsError(try LondonStrategicEdgeProvider.parseCompanyProfilePreview(Data("nope".utf8)))
    }

    func testTelecomProviderSectorMapsToCanonicalButMediaDoesNot() {
        let telecom = StockClassification(
            providerSector: "Communication Services", providerIndustry: "Telecommunications Services"
        )
        let media = StockClassification(
            providerSector: "Communication Services", providerIndustry: "Entertainment"
        )
        let manual = StockClassification(
            providerSector: "Communication Services", providerIndustry: "Telecommunications Services",
            manualSector: "Technology"
        )

        XCTAssertEqual(telecom.sector, "Telecommunications")
        XCTAssertEqual(telecom.providerSector, "Communication Services")
        XCTAssertEqual(media.sector, "Communication Services")
        XCTAssertEqual(manual.sector, "Technology")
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

    func testMigrationAddsOptionalStockSplitActionType() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let oldStore = try loadContainer(model: "StockypooV15", at: url)
        let old = NSEntityDescription.insertNewObject(forEntityName: "StockSplitEvent", into: oldStore.viewContext)
        old.setValue(UUID(), forKey: "id")
        old.setValue(Date(timeIntervalSince1970: 0), forKey: "effectiveDate")
        old.setValue(NSDecimalNumber(value: 4), forKey: "numerator")
        old.setValue(NSDecimalNumber(value: 1), forKey: "denominator")
        old.setValue("test", forKey: "sourceIdentifier")
        let stock = NSEntityDescription.insertNewObject(forEntityName: "Stock", into: oldStore.viewContext)
        stock.setValue(UUID(), forKey: "id")
        for key in ["symbol", "companyName", "exchangeCode", "countryCode"] { stock.setValue("X", forKey: key) }
        old.setValue(stock, forKey: "stock")
        try oldStore.viewContext.save()
        for store in oldStore.persistentStoreCoordinator.persistentStores {
            try oldStore.persistentStoreCoordinator.remove(store)
        }

        let newStore = try loadContainer(model: "StockypooV17", at: url)
        let events = try newStore.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "StockSplitEvent"))
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(events.first?.value(forKey: "actionTypeRawValue"))
    }


    func testMigrationLeavesExistingTradesWithoutASource() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let oldStore = try loadContainer(model: "StockypooV16", at: url)
        let context = oldStore.viewContext
        func insert(_ entity: String) -> NSManagedObject {
            let object = NSEntityDescription.insertNewObject(forEntityName: entity, into: context)
            object.setValue(UUID(), forKey: "id")
            return object
        }
        let stock = insert("Stock")
        for key in ["symbol", "companyName", "exchangeCode", "countryCode"] { stock.setValue("X", forKey: key) }
        let portfolio = insert("Portfolio")
        portfolio.setValue("X", forKey: "name")
        portfolio.setValue(Date(timeIntervalSince1970: 0), forKey: "createdAt")
        let trade = insert("TradeTransaction")
        trade.setValue(stock, forKey: "stock")
        trade.setValue(portfolio, forKey: "portfolio")
        trade.setValue(Date(timeIntervalSince1970: 0), forKey: "executedAt")
        trade.setValue(Date(timeIntervalSince1970: 0), forKey: "marketPriceAsOf")
        try context.save()
        for store in oldStore.persistentStoreCoordinator.persistentStores {
            try oldStore.persistentStoreCoordinator.remove(store)
        }

        let newStore = try loadContainer(model: "StockypooV17", at: url)
        let trades = try newStore.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "TradeTransaction"))
        XCTAssertEqual(trades.count, 1)
        XCTAssertNil(trades.first?.value(forKey: "sourceIdentifier"))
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
    func fetchCompanyProfile(symbol: String, countryCode: String, companyName: String, marketCode: String?) async throws -> CompanyProfileClassification? { profile }
}

 
final class CompanyProfileDetailsTests: XCTestCase {
    func testParsesNumbersTextAndNullMarkers() throws {
        let json = #"{"rows":[{"ceo":"John Ternus","market_cap":5210374988000,"beta":1.089,"is_etf":0,"cusip":"\\N","phone":null,"website":"https://www.apple.com"}]}"#
        let details = try XCTUnwrap(CompanyProfileDetails.parse(Data(json.utf8)))

        XCTAssertEqual(details["ceo"], "John Ternus")
        XCTAssertEqual(details.decimal("market_cap"), Decimal(5_210_374_988_000))
        XCTAssertEqual(details.flag("is_etf"), false)
        XCTAssertNil(details["cusip"])
        XCTAssertNil(details["phone"])
        XCTAssertEqual(details.websiteURL?.host, "www.apple.com")
    }

    func testEmptyRowsGiveNoProfile() throws {
        XCTAssertNil(try CompanyProfileDetails.parse(Data(#"{"rows":[]}"#.utf8)))
    }
}
