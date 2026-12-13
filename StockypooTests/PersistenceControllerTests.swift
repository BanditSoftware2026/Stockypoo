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

        let request = NSFetchRequest<Portfolio>(
            entityName: "Portfolio"
        )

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

    func testMakingPortfolioActiveDeactivatesOtherPortfolios() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let first = Portfolio(
            context: context,
            name: "First Portfolio"
        )

        let second = Portfolio(
            context: context,
            name: "Second Portfolio"
        )

        let third = Portfolio(
            context: context,
            name: "Third Portfolio"
        )

        try second.makeActive(in: context)
        try persistence.save()

        XCTAssertFalse(first.isActive)
        XCTAssertTrue(second.isActive)
        XCTAssertFalse(third.isActive)
    }
    func testArchivingActivePortfolioActivatesMostRecentlyCreatedAvailablePortfolio() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let first = Portfolio(context: context, name: "First Portfolio")
        first.createdAt = Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 1))

        let active = Portfolio(context: context, name: "Active Portfolio")
        active.createdAt = Calendar.current.date(from: DateComponents(year: 2026, month: 2, day: 1))

        let next = Portfolio(context: context, name: "Next Portfolio")
        next.createdAt = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 1))

        try active.makeActive(in: context)
        try active.archive(in: context)
        try persistence.save()

        XCTAssertTrue(active.isArchived)
        XCTAssertFalse(active.isActive)
        XCTAssertFalse(first.isActive)
        XCTAssertFalse(first.isArchived)
        XCTAssertTrue(next.isActive)
        XCTAssertFalse(next.isArchived)
    }

    func testRestoringPortfolioDoesNotAutomaticallyMakeItActive() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let archived = Portfolio(context: context, name: "Archived Portfolio")
        let current = Portfolio(context: context, name: "Current Portfolio")

        try archived.archive(in: context)
        archived.restoreFromArchive()
        try persistence.save()

        XCTAssertFalse(archived.isArchived)
        XCTAssertFalse(archived.isActive)
        XCTAssertTrue(current.isActive)
    }

    func testArchivedPortfolioCannotBeMadeActive() throws {

        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let archived = Portfolio(context: context, name: "Archived Portfolio")
        let current = Portfolio(context: context, name: "Current Portfolio")

        try archived.archive(in: context)
        try archived.makeActive(in: context)
        try persistence.save()

        XCTAssertTrue(archived.isArchived)
        XCTAssertFalse(archived.isActive)
        XCTAssertTrue(current.isActive)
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

        let request = NSFetchRequest<Stock>(entityName: "Stock")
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

        let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        let savedPrice = try XCTUnwrap(context.fetch(priceRequest).first)
        XCTAssertEqual(savedPrice.stock?.symbol, "VOD")
        XCTAssertEqual(savedPrice.closePrice?.decimalValue, Decimal(string: "70.95"))
        XCTAssertEqual(savedPrice.volume, 1_250_000)
        XCTAssertEqual(savedPrice.currencyCode, "GBP")

        let dividendRequest = NSFetchRequest<MarketDividendEvent>(entityName: "MarketDividendEvent")
        let savedDividend = try XCTUnwrap(context.fetch(dividendRequest).first)
        XCTAssertEqual(savedDividend.stock?.symbol, "VOD")
        XCTAssertEqual(savedDividend.amountPerShare?.decimalValue, Decimal(string: "0.045"))

        let rateRequest = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
        let savedRate = try XCTUnwrap(context.fetch(rateRequest).first)
        XCTAssertEqual(savedRate.baseCurrencyCode, "USD")
        XCTAssertEqual(savedRate.quoteCurrencyCode, "GBP")
        XCTAssertEqual(savedRate.rate?.decimalValue, Decimal(string: "0.79"))
    }


    func testSimulationRulesSeederCreatesInitialDefaults() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let taxYearRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(taxYearRequest).first)

        XCTAssertEqual(rules.annualCGTExemptionGBP?.decimalValue, Decimal(5000))
        XCTAssertEqual(rules.dividendAllowanceGBP?.decimalValue, Decimal.zero)
        XCTAssertEqual(rules.rulesVersion, "1.0")

        let bandRequest = NSFetchRequest<TaxBand>(entityName: "TaxBand")
        bandRequest.predicate = NSPredicate(format: "taxYearRules == %@", rules)
        let bands = try context.fetch(bandRequest)

        let capitalGainsBand = try XCTUnwrap(bands.first {
            $0.taxTypeRawValue == SimulationTaxType.capitalGains.rawValue
        })
        let dividendBand = try XCTUnwrap(bands.first {
            $0.taxTypeRawValue == SimulationTaxType.dividend.rawValue
        })

        XCTAssertEqual(capitalGainsBand.rate?.decimalValue, Decimal(string: "0.40"))
        XCTAssertNil(capitalGainsBand.upperThresholdGBP)
        XCTAssertEqual(dividendBand.rate?.decimalValue, Decimal.zero)

        let settingsRequest = NSFetchRequest<SimulationSettings>(entityName: "SimulationSettings")
        settingsRequest.predicate = NSPredicate(format: "settingsKey == %@", "default")
        let settings = try XCTUnwrap(context.fetch(settingsRequest).first)

        XCTAssertEqual(settings.buyCommissionRate?.decimalValue, Decimal(string: "0.005"))
        XCTAssertEqual(settings.sellCommissionRate?.decimalValue, Decimal(string: "0.005"))
    }

    func testSimulationRulesSeederPreservesExistingUserChanges() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        let taxYearRequest = NSFetchRequest<TaxYearRules>(entityName: "TaxYearRules")
        taxYearRequest.predicate = NSPredicate(format: "taxYear == %@", "2026/27")
        let rules = try XCTUnwrap(context.fetch(taxYearRequest).first)

        let settingsRequest = NSFetchRequest<SimulationSettings>(entityName: "SimulationSettings")
        settingsRequest.predicate = NSPredicate(format: "settingsKey == %@", "default")
        let settings = try XCTUnwrap(context.fetch(settingsRequest).first)

        rules.annualCGTExemptionGBP = NSDecimalNumber(value: 6000)
        settings.buyCommissionRate = NSDecimalNumber(string: "0.01")
        try context.save()

        try SimulationRulesSeeder.seedDefaultsIfNeeded(in: context)

        XCTAssertEqual(rules.annualCGTExemptionGBP?.decimalValue, Decimal(6000))
        XCTAssertEqual(settings.buyCommissionRate?.decimalValue, Decimal(string: "0.01"))
    }

}
