import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class MarketDataImportServiceTests: XCTestCase {

    func testImportInsertsThenUpdatesExistingTradingDates() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let service = MarketDataImportService()
        let firstDate = utcDate(year: 2026, month: 12, day: 8)
        let secondDate = utcDate(year: 2026, month: 12, day: 9)

        let initialResult = try service.importDailyPrices(
            [
                pricePoint(on: firstDate, close: "70.95"),
                pricePoint(on: secondDate, close: "71.10")
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        XCTAssertEqual(initialResult.insertedCount, 2)
        XCTAssertEqual(initialResult.updatedCount, 0)
        try context.save()

        let correctedResult = try service.importDailyPrices(
            [
                pricePoint(on: firstDate, close: "71.05"),
                pricePoint(on: secondDate, close: "71.10")
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        XCTAssertEqual(correctedResult.insertedCount, 0)
        XCTAssertEqual(correctedResult.updatedCount, 2)
        try context.save()

        let request = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        request.predicate = NSPredicate(format: "stock == %@", stock)
        let savedBars = try context.fetch(request)

        XCTAssertEqual(savedBars.count, 2)

        let correctedBar = try XCTUnwrap(
            savedBars.first(where: { $0.tradingDate == firstDate })
        )
        XCTAssertEqual(
            correctedBar.closePrice?.decimalValue,
            Decimal(string: "71.05")
        )
    }

    func testImportRejectsInconsistentOHLCValues() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let date = utcDate(year: 2026, month: 12, day: 9)

        let invalidPoint = MarketDataPricePoint(
            tradingDate: date,
            openPrice: Decimal(string: "70.00")!,
            highPrice: Decimal(string: "69.00")!,
            lowPrice: Decimal(string: "68.00")!,
            closePrice: Decimal(string: "70.50")!,
            adjustedClosePrice: nil,
            volume: 100,
            currencyCode: "GBP"
        )

        XCTAssertThrowsError(
            try MarketDataImportService().importDailyPrices(
                [invalidPoint],
                for: stock,
                sourceIdentifier: "test-provider",
                in: context
            )
        )

        let request = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        XCTAssertEqual(try context.fetch(request).count, 0)
    }

    func testImportRejectsCurrencyMismatch() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let date = utcDate(year: 2026, month: 12, day: 9)

        let wrongCurrencyPoint = MarketDataPricePoint(
            tradingDate: date,
            openPrice: Decimal(string: "70.00")!,
            highPrice: Decimal(string: "71.00")!,
            lowPrice: Decimal(string: "69.00")!,
            closePrice: Decimal(string: "70.50")!,
            adjustedClosePrice: nil,
            volume: 100,
            currencyCode: "USD"
        )

        XCTAssertThrowsError(
            try MarketDataImportService().importDailyPrices(
                [wrongCurrencyPoint],
                for: stock,
                sourceIdentifier: "test-provider",
                in: context
            )
        )
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    private func pricePoint(
        on date: Date,
        close: String
    ) -> MarketDataPricePoint {
        MarketDataPricePoint(
            tradingDate: date,
            openPrice: Decimal(string: "70.10")!,
            highPrice: Decimal(string: "71.20")!,
            lowPrice: Decimal(string: "69.80")!,
            closePrice: Decimal(string: close)!,
            adjustedClosePrice: nil,
            volume: 1_250_000,
            currencyCode: "GBP"
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(
            from: DateComponents(year: year, month: month, day: day)
        )!
    }
}
