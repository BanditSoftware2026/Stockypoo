//
//  PersistenceControllerTests.swift
//  StockypooTests
//
//  Created by graeme carmichael on 10/12/2026.
//

import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class PersistenceControllerTests: XCTestCase {

    func testArchivingAndRestoringPortfolioOnlyChangesArchivedStatus() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test Portfolio")

        XCTAssertFalse(portfolio.isArchived)
        portfolio.archive()
        XCTAssertTrue(portfolio.isArchived)
        portfolio.restoreFromArchive()
        XCTAssertFalse(portfolio.isArchived)

        try persistence.save()
    }

    func testPortfolioCanBeCreatedSavedAndFetched() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let expectedStartDate = Calendar.current.date(
            from: DateComponents(year: 2026, month: 1, day: 15)
        )!

        let _ = Portfolio(
            context: context,
            name: "Persistence Test",
            startingCapitalGBP: 125_000,
            startDate: expectedStartDate
        )

        try persistence.save()

        let request: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()

        request.predicate = NSPredicate(
            format: "name == %@",
            "Persistence Test"
        )

        let results = try context.fetch(request)

        XCTAssertEqual(results.count, 1)

        let fetched = try XCTUnwrap(results.first)

        XCTAssertEqual(fetched.name, "Persistence Test")
        XCTAssertEqual(fetched.availableCashGBP, 125_000)
        XCTAssertEqual(fetched.baseCurrencyCode, "GBP")
        XCTAssertEqual(fetched.startDate, expectedStartDate)
    }





    func testStockCanBeCreatedSavedAndFetchedWithWatchlistState() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let stock = Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP",
            assetType: .stock,
            isWatchlisted: true
        )

        try persistence.save()

        let request: NSFetchRequest<Stock> = Stock.fetchRequest()
        request.predicate = NSPredicate(format: "symbol == %@", "VOD")
        let fetched = try XCTUnwrap(context.fetch(request).first)

        XCTAssertEqual(fetched.companyName, "Vodafone Group")
        XCTAssertEqual(fetched.exchangeCode, "LSE")
        XCTAssertEqual(fetched.countryCode, "GB")
        XCTAssertEqual(fetched.currencyCode, "GBP")
        XCTAssertEqual(fetched.assetType, .stock)
        XCTAssertTrue(fetched.isWatchlisted)
        XCTAssertEqual(stock.objectID, fetched.objectID)
    }


    func testMarketDataRecordsCanBeCreatedSavedAndFetched() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let stock = Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )

        let tradingDate = Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 9)
        )!

        _ = DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: tradingDate,
            openPrice: Decimal(string: "70.10")!,
            highPrice: Decimal(string: "71.20")!,
            lowPrice: Decimal(string: "69.80")!,
            closePrice: Decimal(string: "70.95")!,
            adjustedClosePrice: Decimal(string: "70.90"),
            volume: 1_250_000,
            currencyCode: "GBP",
            sourceIdentifier: "test-provider"
        )

        _ = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: tradingDate,
            amountPerShare: Decimal(string: "0.045")!,
            currencyCode: "GBP",
            paymentDate: tradingDate,
            sourceIdentifier: "test-provider"
        )

        _ = ExchangeRate(
            context: context,
            rateDate: tradingDate,
            baseCurrencyCode: "USD",
            quoteCurrencyCode: "GBP",
            rate: Decimal(string: "0.79")!,
            sourceIdentifier: "test-fx"
        )

        try persistence.save()

        let priceRequest: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        let savedPrice = try XCTUnwrap(context.fetch(priceRequest).first)
        XCTAssertEqual(savedPrice.stock?.symbol, "VOD")
        XCTAssertEqual(savedPrice.closePrice?.decimalValue, Decimal(string: "70.95"))
        XCTAssertEqual(savedPrice.volume, 1_250_000)
        XCTAssertEqual(savedPrice.currencyCode, "GBP")

        let dividendRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let savedDividend = try XCTUnwrap(context.fetch(dividendRequest).first)
        XCTAssertEqual(savedDividend.stock?.symbol, "VOD")
        XCTAssertEqual(savedDividend.amountPerShare?.decimalValue, Decimal(string: "0.045"))

        let rateRequest: NSFetchRequest<ExchangeRate> = ExchangeRate.fetchRequest()
        let savedRate = try XCTUnwrap(context.fetch(rateRequest).first)
        XCTAssertEqual(savedRate.baseCurrencyCode, "USD")
        XCTAssertEqual(savedRate.quoteCurrencyCode, "GBP")
        XCTAssertEqual(savedRate.rate?.decimalValue, Decimal(string: "0.79"))
    }


    func testSimulationRulesSeederCreatesInitialDefaults() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let taxYearRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(taxYearRequest).first)

        XCTAssertEqual(rules.annualCGTExemptionGBP?.decimalValue, Decimal(3000))
        XCTAssertEqual(rules.capitalGainsTaxRate?.decimalValue, Decimal(string: "0.24"))
        XCTAssertEqual(rules.dividendTaxRate?.decimalValue, Decimal(string: "0.3575"))
        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal(500))
        XCTAssertEqual(rules.rulesVersion, "3.0-hmrc-higher-rate")

        var ukCalendar = Calendar(identifier: .gregorian)
        ukCalendar.timeZone = TimeZone(identifier: "Europe/London")!
        let startComponents = ukCalendar.dateComponents(
            [.year, .month, .day, .hour],
            from: try XCTUnwrap(rules.startDate)
        )
        let endComponents = ukCalendar.dateComponents(
            [.year, .month, .day, .hour],
            from: try XCTUnwrap(rules.endDate)
        )
        XCTAssertEqual(startComponents.year, 2026)
        XCTAssertEqual(startComponents.month, 4)
        XCTAssertEqual(startComponents.day, 6)
        XCTAssertEqual(startComponents.hour, 0)
        XCTAssertEqual(endComponents.year, 2027)
        XCTAssertEqual(endComponents.month, 4)
        XCTAssertEqual(endComponents.day, 5)
        XCTAssertEqual(endComponents.hour, 0)

        let bandRequest: NSFetchRequest<TaxBand> = TaxBand.fetchRequest()
        XCTAssertEqual(try context.count(for: bandRequest), 0)

        let settingsRequest: NSFetchRequest<SimulationSettings> = SimulationSettings.fetchRequest()
        settingsRequest.predicate = NSPredicate(format: "settingsKey == %@", "default")
        let settings = try XCTUnwrap(context.fetch(settingsRequest).first)

        XCTAssertEqual(settings.buyCommissionRate?.decimalValue, Decimal(string: "0.005"))
        XCTAssertEqual(settings.sellCommissionRate?.decimalValue, Decimal(string: "0.005"))
    }


    func testHistoricalTaxDefaultsUseHigherRateInvestorProfile() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let request: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        let rules = try context.fetch(request)
        XCTAssertEqual(rules.count, 11)

        func rule(_ year: String) throws -> TaxYearRules {
            let lookup: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
            lookup.fetchLimit = 1
            lookup.predicate = NSPredicate(format: "taxYear == %@", year)
            return try XCTUnwrap(context.fetch(lookup).first)
        }

        let dividend2016 = try rule("2016/17")
        XCTAssertEqual(dividend2016.dividendAllowanceGBP?.decimalValue, Decimal(5000))
        XCTAssertEqual(dividend2016.dividendTaxRate?.decimalValue, Decimal(string: "0.325"))

        let year2023 = try rule("2023/24")
        XCTAssertEqual(year2023.annualCGTExemptionGBP?.decimalValue, Decimal(6000))
        XCTAssertEqual(year2023.dividendAllowanceGBP?.decimalValue, Decimal(1000))
        XCTAssertEqual(year2023.capitalGainsTaxRate?.decimalValue, Decimal(string: "0.20"))

        let year2026 = try rule("2026/27")
        XCTAssertEqual(year2026.annualCGTExemptionGBP?.decimalValue, Decimal(3000))
        XCTAssertEqual(year2026.dividendAllowanceGBP?.decimalValue, Decimal(500))
        XCTAssertEqual(year2026.capitalGainsTaxRate?.decimalValue, Decimal(string: "0.24"))
        XCTAssertEqual(year2026.dividendTaxRate?.decimalValue, Decimal(string: "0.3575"))
    }

    func testSimulationRulesSeederMigratesLegacyBandRates() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let rules = TaxYearRules(context: context)
        rules.id = UUID()
        rules.taxYear = "2025/26"
        rules.startDate = Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2025, month: 4, day: 6)
        )
        rules.endDate = Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2026, month: 4, day: 5)
        )
        rules.annualCGTExemptionGBP = NSDecimalNumber(value: 3000)
        rules.dividendAllowanceGBP = NSDecimalNumber(value: 0)
        rules.rulesVersion = "1.0"
        rules.createdAt = Date()
        rules.updatedAt = Date()

        let capitalGainsBand = TaxBand(context: context)
        capitalGainsBand.id = UUID()
        capitalGainsBand.taxYearRules = rules
        capitalGainsBand.taxTypeRawValue = SimulationTaxType.capitalGains.rawValue
        capitalGainsBand.lowerThresholdGBP = NSDecimalNumber.zero
        capitalGainsBand.rate = NSDecimalNumber(string: "0.22")
        capitalGainsBand.sortOrder = 0

        let dividendBand = TaxBand(context: context)
        dividendBand.id = UUID()
        dividendBand.taxYearRules = rules
        dividendBand.taxTypeRawValue = SimulationTaxType.dividend.rawValue
        dividendBand.lowerThresholdGBP = NSDecimalNumber.zero
        dividendBand.rate = NSDecimalNumber(string: "0.08")
        dividendBand.sortOrder = 0

        try context.save()
        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        XCTAssertEqual(rules.capitalGainsTaxRate?.decimalValue, Decimal(string: "0.22"))
        XCTAssertEqual(rules.dividendTaxRate?.decimalValue, Decimal(string: "0.08"))
        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal(500))
        XCTAssertEqual(rules.rulesVersion, "2.0")

        let bandRequest: NSFetchRequest<TaxBand> = TaxBand.fetchRequest()
        XCTAssertEqual(try context.count(for: bandRequest), 0)
    }

    func testSimulationRulesSeederMigratesOldUTCTaxYearBoundariesToUKMidnight() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let oldStart = utcCalendar.date(
            from: DateComponents(year: 2025, month: 4, day: 6)
        )!
        let oldEnd = utcCalendar.date(
            from: DateComponents(year: 2026, month: 4, day: 5)
        )!

        let rules = TaxYearRules(
            context: context,
            taxYear: "2025/26",
            startDate: oldStart,
            endDate: oldEnd,
            annualCGTExemptionGBP: 3000,
            capitalGainsTaxRate: Decimal(string: "0.24")!,
            dividendTaxRate: Decimal(string: "0.10")!,
            dividendAllowanceGBP: 500,
            rulesVersion: "2.2"
        )

        try context.save()
        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        var ukCalendar = Calendar(identifier: .gregorian)
        ukCalendar.timeZone = TimeZone(identifier: "Europe/London")!
        let start = try XCTUnwrap(rules.startDate)
        let end = try XCTUnwrap(rules.endDate)

        XCTAssertNotEqual(start, oldStart)
        XCTAssertNotEqual(end, oldEnd)
        XCTAssertEqual(ukCalendar.component(.hour, from: start), 0)
        XCTAssertEqual(ukCalendar.component(.hour, from: end), 0)
        XCTAssertEqual(ukCalendar.component(.day, from: start), 6)
        XCTAssertEqual(ukCalendar.component(.day, from: end), 5)
    }

    func testSimulationRulesSeederPreservesZeroAllowanceOnCurrentRules() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let rules = TaxYearRules(
            context: context,
            taxYear: "2025/26",
            startDate: Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2025, month: 4, day: 6)
            )!,
            endDate: Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2026, month: 4, day: 5)
            )!,
            annualCGTExemptionGBP: 3000,
            capitalGainsTaxRate: Decimal(string: "0.24")!,
            dividendTaxRate: Decimal(string: "0.10")!,
            dividendAllowanceGBP: .zero,
            rulesVersion: "2.2"
        )

        try context.save()
        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal.zero)
        XCTAssertEqual(rules.rulesVersion, "2.2")
    }

    func testSimulationRulesSeederMarksLegacyRowsMigratedWithoutChangingExistingAllowance() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let rules = TaxYearRules(
            context: context,
            taxYear: "2024/25",
            startDate: Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2024, month: 4, day: 6)
            )!,
            endDate: Calendar(identifier: .gregorian).date(
                from: DateComponents(year: 2025, month: 4, day: 5)
            )!,
            annualCGTExemptionGBP: 3000,
            capitalGainsTaxRate: Decimal(string: "0.24")!,
            dividendTaxRate: Decimal(string: "0.10")!,
            dividendAllowanceGBP: 750,
            rulesVersion: "1.0"
        )

        try context.save()
        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal(750))
        XCTAssertEqual(rules.rulesVersion, "2.0")
    }

    func testCommissionRateUsesConfiguredRates() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        // PersistenceController seeds a default settings row when its store loads.
        // Update that row rather than inserting a duplicate settingsKey == "default".
        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let request: NSFetchRequest<SimulationSettings> = SimulationSettings.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "settingsKey == %@", "default")
        let settings = try XCTUnwrap(context.fetch(request).first)

        settings.buyCommissionRate = NSDecimalNumber(string: "0.0125")
        settings.sellCommissionRate = NSDecimalNumber(string: "0.0075")
        try context.save()

        XCTAssertEqual(
            try SimulationSettings.commissionRate(for: .buy, in: context),
            Decimal(string: "0.0125")!
        )
        XCTAssertEqual(
            try SimulationSettings.commissionRate(for: .sell, in: context),
            Decimal(string: "0.0075")!
        )
    }

    func testSimulationRulesSeederPreservesExistingUserChanges() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let taxYearRequest: NSFetchRequest<TaxYearRules> = TaxYearRules.fetchRequest()
        taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(taxYearRequest).first)

        let settingsRequest: NSFetchRequest<SimulationSettings> = SimulationSettings.fetchRequest()
        settingsRequest.predicate = NSPredicate(format: "settingsKey == %@", "default")
        let settings = try XCTUnwrap(context.fetch(settingsRequest).first)

        rules.annualCGTExemptionGBP = NSDecimalNumber(value: 6000)
        rules.capitalGainsTaxRate = NSDecimalNumber(string: "0.25")
        rules.dividendTaxRate = NSDecimalNumber(string: "0.12")
        rules.dividendAllowanceGBP = NSDecimalNumber(value: 750)
        settings.buyCommissionRate = NSDecimalNumber(string: "0.01")
        try context.save()

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        XCTAssertEqual(rules.annualCGTExemptionGBP?.decimalValue, Decimal(6000))
        XCTAssertEqual(rules.capitalGainsTaxRate?.decimalValue, Decimal(string: "0.25"))
        XCTAssertEqual(rules.dividendTaxRate?.decimalValue, Decimal(string: "0.12"))
        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal(750))
        XCTAssertEqual(settings.buyCommissionRate?.decimalValue, Decimal(string: "0.01"))
    }

    
    func testWaitForTaxCashMigrationReturnsWhenNoMigrationWasScheduled() async {
        // In-memory stores skip the one-off migration, so waiting must not hang.
        let persistence = PersistenceController(inMemory: true)
        await persistence.waitForTaxCashMigration()
    }

}

final class PersistenceMigrationTests: XCTestCase {

    func testV17PriceHistorySurvivesMigrationToV18() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("Stockypoo.sqlite")

        let firstDay = Date(timeIntervalSince1970: 1_790_000_000)
        let secondDay = firstDay.addingTimeInterval(86_400)
        try makeV17Store(at: storeURL, tradingDates: [firstDay, secondDay])

        // The app's shared model instance, so that no entity is registered twice.
        let currentModel = PersistenceController(inMemory: true).container.managedObjectModel

        // Guards the test itself: the store on disk must really need migrating.
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
            ofType: NSSQLiteStoreType, at: storeURL
        )
        XCTAssertFalse(currentModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: metadata))

        let container = NSPersistentContainer(name: "Stockypoo", managedObjectModel: currentModel)
        let description = NSPersistentStoreDescription(url: storeURL)
        // The same options that PersistenceController sets.
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        container.persistentStoreDescriptions = [description]
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        XCTAssertNil(loadError)

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "tradingDate", ascending: true)]
        let bars = try container.viewContext.fetch(request)

        XCTAssertEqual(bars.map(\.tradingDate), [firstDay, secondDay])
        for bar in bars {
            XCTAssertEqual(bar.stock?.symbol, "VOD")
            XCTAssertEqual(bar.openPrice?.decimalValue, Decimal(string: "70.10"))
            XCTAssertEqual(bar.highPrice?.decimalValue, Decimal(string: "71.20"))
            XCTAssertEqual(bar.lowPrice?.decimalValue, Decimal(string: "69.80"))
            XCTAssertEqual(bar.closePrice?.decimalValue, Decimal(string: "70.95"))
            XCTAssertEqual(bar.adjustedClosePrice?.decimalValue, Decimal(string: "70.90"))
            XCTAssertEqual(bar.volume, 1_250_000)
            XCTAssertEqual(bar.currencyCode, "GBP")
            XCTAssertEqual(bar.sourceIdentifier, "migration-test")
            XCTAssertNil(bar.volumeCoin)
        }
    }

    /// Writes a SQLite store with the V17 model. Plain managed objects are used
    /// because the app's classes describe the current model.
    private func makeV17Store(at storeURL: URL, tradingDates: [Date]) throws {
        let modelURL = try XCTUnwrap(
            Bundle(for: PersistenceController.self).url(
                forResource: "StockypooV17", withExtension: "mom", subdirectory: "Stockypoo.momd"
            )
        )
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
        model.entities.forEach { $0.managedObjectClassName = NSStringFromClass(NSManagedObject.self) }

        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: storeURL
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator

        let stock = NSEntityDescription.insertNewObject(forEntityName: "Stock", into: context)
        stock.setValuesForKeys([
            "id": UUID(),
            "symbol": "VOD",
            "companyName": "Vodafone Group",
            "exchangeCode": "LSE",
            "countryCode": "GB",
            "currencyCode": "GBP"
        ])

        for tradingDate in tradingDates {
            let bar = NSEntityDescription.insertNewObject(forEntityName: "DailyPriceBar", into: context)
            bar.setValuesForKeys([
                "id": UUID(),
                "stock": stock,
                "tradingDate": tradingDate,
                "fetchedAt": tradingDate,
                "openPrice": NSDecimalNumber(string: "70.10"),
                "highPrice": NSDecimalNumber(string: "71.20"),
                "lowPrice": NSDecimalNumber(string: "69.80"),
                "closePrice": NSDecimalNumber(string: "70.95"),
                "adjustedClosePrice": NSDecimalNumber(string: "70.90"),
                "volume": NSNumber(value: 1_250_000),
                "currencyCode": "GBP",
                "sourceIdentifier": "migration-test"
            ])
        }

        try context.save()
        try coordinator.remove(store)
    }
}
