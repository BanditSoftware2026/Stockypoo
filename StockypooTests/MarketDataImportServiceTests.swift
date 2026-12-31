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

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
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

    func testImportPreservesPenceCurrencyAsGBX() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let date = utcDate(year: 2026, month: 12, day: 9)
        let point = MarketDataPricePoint(
            tradingDate: date,
            openPrice: Decimal(string: "250.0")!,
            highPrice: Decimal(string: "255.0")!,
            lowPrice: Decimal(string: "248.0")!,
            closePrice: Decimal(string: "252.5")!,
            adjustedClosePrice: nil,
            volume: 100,
            currencyCode: "GBp"
        )

        _ = try MarketDataImportService().importDailyPrices(
            [point],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        let savedBar = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(savedBar.currencyCode, "GBX")
        XCTAssertEqual(stock.currencyCode, "GBX")
        XCTAssertEqual(savedBar.closePrice?.decimalValue, Decimal(string: "252.5"))
    }

    func testImportPersistsFractionalCoinVolume() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        stock.currencyCode = "USDT"
        let date = utcDate(year: 2026, month: 12, day: 30)
        let point = MarketDataPricePoint(
            tradingDate: date,
            openPrice: Decimal(87000),
            highPrice: Decimal(88000),
            lowPrice: Decimal(86000),
            closePrice: Decimal(87500),
            adjustedClosePrice: nil,
            volume: 0,
            volumeCoin: Decimal(string: "112.61536"),
            currencyCode: "USDT"
        )

        _ = try MarketDataImportService().importDailyPrices(
            [point],
            for: stock,
            sourceIdentifier: "london-strategic-edge",
            in: context
        )
        try context.save()

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        let savedBar = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(savedBar.volumeCoin?.decimalValue, Decimal(string: "112.61536"))
        XCTAssertEqual(savedBar.currencyCode, "USDT")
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

        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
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

    func testDividendImportPersistsProviderTypeAndFrequency() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let exDate = utcDate(year: 2026, month: 12, day: 8)

        let event = MarketDataDividendEvent(
            exDate: exDate,
            amountPerShare: Decimal(string: "0.42")!,
            currencyCode: "GBP",
            paymentDate: utcDate(year: 2027, month: 1, day: 8),
            recordDate: nil,
            eventTypeRawValue: "cash",
            dividendType: "Regular",
            frequency: 4
        )

        _ = try MarketDataImportService().importDividendEvents(
            [event],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let saved = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(saved.value(forKey: "dividendType") as? String, "Regular")
        XCTAssertEqual((saved.value(forKey: "frequency") as? NSNumber)?.intValue, 4)
    }

    func testDividendImportInsertsThenUpdatesExistingEvents() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let service = MarketDataImportService()
        let exDate = utcDate(year: 2026, month: 12, day: 8)
        let paymentDate = utcDate(year: 2027, month: 1, day: 8)

        let initialResult = try service.importDividendEvents(
            [
                dividendEvent(
                    exDate: exDate,
                    amount: "0.42",
                    paymentDate: paymentDate
                )
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        XCTAssertEqual(initialResult.insertedCount, 1)
        XCTAssertEqual(initialResult.updatedCount, 0)
        try context.save()

        let correctedResult = try service.importDividendEvents(
            [
                dividendEvent(
                    exDate: exDate,
                    amount: "0.45",
                    paymentDate: paymentDate
                )
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        XCTAssertEqual(correctedResult.insertedCount, 0)
        XCTAssertEqual(correctedResult.updatedCount, 1)
        try context.save()

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.predicate = NSPredicate(format: "stock == %@", stock)
        let savedEvents = try context.fetch(request)

        XCTAssertEqual(savedEvents.count, 1)
        XCTAssertEqual(
            savedEvents.first?.amountPerShare?.decimalValue,
            Decimal(string: "0.45")
        )
    }

    func testStockSplitImportDoesNotOverwriteAnotherSource() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let date = utcDate(year: 2026, month: 12, day: 8)
        let service = MarketDataImportService()

        _ = try service.importStockSplitEvents(
            [
                MarketDataStockSplitEvent(
                    effectiveDate: date,
                    numerator: Decimal(2),
                    denominator: Decimal(1)
                )
            ],
            for: stock,
            sourceIdentifier: "provider-a",
            in: context
        )
        _ = try service.importStockSplitEvents(
            [
                MarketDataStockSplitEvent(
                    effectiveDate: date,
                    numerator: Decimal(3),
                    denominator: Decimal(1)
                )
            ],
            for: stock,
            sourceIdentifier: "provider-b",
            in: context
        )

        let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        let saved = try context.fetch(request)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(Set(saved.compactMap(\.sourceIdentifier)), ["provider-a", "provider-b"])
    }

    func testEmptyStockSplitResponsePreservesCachedEvents() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let splitDate = utcDate(year: 2026, month: 12, day: 8)
        let range = MarketDataDateRange(
            start: utcDate(year: 2026, month: 12, day: 1),
            end: utcDate(year: 2026, month: 12, day: 31)
        )

        _ = try MarketDataImportService().importStockSplitEvents(
            [
                MarketDataStockSplitEvent(
                    effectiveDate: splitDate,
                    numerator: Decimal(4),
                    denominator: Decimal(1)
                )
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )
        try context.save()

        let result = try MarketDataImportService().importStockSplitEvents(
            [],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context,
            replacingRanges: [range]
        )

        XCTAssertEqual(result.deletedCount, 0)
        let request: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        XCTAssertEqual(try context.fetch(request).count, 1)
    }

    func testDividendImportRemovesCancelledAndMovedEventsWithinRefreshedRanges() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let service = MarketDataImportService()
        let oldDate = utcDate(year: 2026, month: 12, day: 8)
        let cancelledDate = utcDate(year: 2026, month: 12, day: 20)
        let movedDate = utcDate(year: 2026, month: 12, day: 9)
        let range = MarketDataDateRange(
            start: utcDate(year: 2026, month: 12, day: 1),
            end: utcDate(year: 2026, month: 12, day: 31)
        )

        _ = try service.importDividendEvents(
            [
                dividendEvent(exDate: oldDate, amount: "0.42"),
                dividendEvent(exDate: cancelledDate, amount: "0.30")
            ],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )
        try context.save()

        let result = try service.importDividendEvents(
            [dividendEvent(exDate: movedDate, amount: "0.42")],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context,
            replacingRanges: [range]
        )

        XCTAssertEqual(result.insertedCount, 1)
        XCTAssertEqual(result.deletedCount, 2)

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let saved = try context.fetch(request)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.exDate, movedDate)
    }

    func testDividendImportPreservesPenceCurrencyAsGBX() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let event = MarketDataDividendEvent(
            exDate: utcDate(year: 2026, month: 12, day: 8),
            amountPerShare: Decimal(string: "12.5")!,
            currencyCode: "GBp",
            paymentDate: nil,
            recordDate: nil,
            eventTypeRawValue: "cash"
        )

        _ = try MarketDataImportService().importDividendEvents(
            [event],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let saved = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(saved.currencyCode, "GBX")
        XCTAssertEqual(saved.amountPerShare?.decimalValue, Decimal(string: "12.5"))
    }

    func testDividendImportDoesNotOverwriteAnotherSource() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let date = utcDate(year: 2026, month: 12, day: 8)
        let service = MarketDataImportService()

        _ = try service.importDividendEvents(
            [dividendEvent(exDate: date, amount: "0.42")],
            for: stock,
            sourceIdentifier: "provider-a",
            in: context
        )
        _ = try service.importDividendEvents(
            [dividendEvent(exDate: date, amount: "0.45")],
            for: stock,
            sourceIdentifier: "provider-b",
            in: context
        )

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let saved = try context.fetch(request)
        XCTAssertEqual(saved.count, 2)
        XCTAssertEqual(Set(saved.compactMap(\.sourceIdentifier)), ["provider-a", "provider-b"])
    }

    func testEmptyDividendResponseDoesNotDeleteCachedEvents() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let service = MarketDataImportService()
        let date = utcDate(year: 2026, month: 12, day: 8)
        let range = MarketDataDateRange(
            start: utcDate(year: 2026, month: 12, day: 1),
            end: utcDate(year: 2026, month: 12, day: 31)
        )

        _ = try service.importDividendEvents(
            [dividendEvent(exDate: date, amount: "0.42")],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )
        try context.save()

        let result = try service.importDividendEvents(
            [],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context,
            replacingRanges: [range]
        )

        XCTAssertEqual(result.deletedCount, 0)
        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        XCTAssertEqual(try context.fetch(request).count, 1)
    }

    func testDividendImportAcceptsForeignCurrencyForHistoricalFXConversion() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let event = MarketDataDividendEvent(
            exDate: utcDate(year: 2026, month: 12, day: 8),
            amountPerShare: Decimal(string: "0.42")!,
            currencyCode: "USD",
            paymentDate: nil,
            recordDate: nil,
            eventTypeRawValue: "cash"
        )

        let result = try MarketDataImportService().importDividendEvents(
            [event],
            for: stock,
            sourceIdentifier: "test-provider",
            in: context
        )

        XCTAssertEqual(result.insertedCount, 1)
        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        let saved = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(saved.currencyCode, "USD")
        XCTAssertEqual(saved.amountPerShare?.decimalValue, Decimal(string: "0.42"))
    }

    func testDividendImportRejectsDuplicateEventsInOneBatch() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = makeStock(in: context)
        let eventDate = utcDate(year: 2026, month: 12, day: 8)
        let events = [
            dividendEvent(exDate: eventDate, amount: "0.42"),
            dividendEvent(exDate: eventDate, amount: "0.45")
        ]

        XCTAssertThrowsError(
            try MarketDataImportService().importDividendEvents(
                events,
                for: stock,
                sourceIdentifier: "test-provider",
                in: context
            )
        )

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        XCTAssertEqual(try context.fetch(request).count, 0)
    }

    private func dividendEvent(
        exDate: Date,
        amount: String,
        paymentDate: Date? = nil
    ) -> MarketDataDividendEvent {
        MarketDataDividendEvent(
            exDate: exDate,
            amountPerShare: Decimal(string: amount)!,
            currencyCode: "GBP",
            paymentDate: paymentDate,
            recordDate: nil,
            eventTypeRawValue: "cash"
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
