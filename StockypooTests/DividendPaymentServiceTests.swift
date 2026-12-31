import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendPaymentServiceTests: XCTestCase {

    func testCreditsNetDividendAndCreatesLinkedRecords() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)

        let result = try DividendPaymentService().process(
            calculation,
            for: portfolio,
            stock: stock,
            processingDate: utcDate(year: 2027, month: 1, day: 10),
            in: context
        )

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "1058.0125")!)
        XCTAssertEqual((result.dividendRecord.netAmountGBP ?? .zero).decimalValue, Decimal(string: "58.0125")!)
        XCTAssertEqual(result.dividendRecord.dividendEventID, calculation.dividendEventID)
        XCTAssertEqual(result.taxTransaction.eventType, .dividend)
        XCTAssertEqual((result.taxTransaction.taxableAmountGBP ?? .zero).decimalValue, Decimal(string: "68.25")!)
        XCTAssertEqual((result.taxTransaction.estimatedTaxGBP ?? .zero).decimalValue, Decimal(string: "3.4125")!)
        XCTAssertEqual(result.taxTransaction.dividendRecordID, result.dividendRecord.id)
        XCTAssertEqual(result.taxTransaction.taxYear, "2026/27")
        XCTAssertEqual((portfolio.taxPaidGBP ?? .zero).decimalValue, Decimal(string: "10.2375")!)
    }

    func testPreventsProcessingSameDividendTwice() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)
        let service = DividendPaymentService()

        _ = try service.process(
            calculation,
            for: portfolio,
            stock: stock,
            processingDate: utcDate(year: 2027, month: 1, day: 10),
            in: context
        )

        XCTAssertThrowsError(
            try service.process(
                calculation,
                for: portfolio,
                stock: stock,
                processingDate: utcDate(year: 2027, month: 1, day: 10),
                in: context
            )
        ) { error in
            XCTAssertEqual(error as? DividendPaymentError, .alreadyProcessed)
        }

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, Decimal(string: "1058.0125")!)
    }

    func testDoesNotProcessBeforePaymentDate() {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
        let stock = makeStock(in: context)
        let calculation = makeCalculation(portfolio: portfolio, stock: stock)

        XCTAssertThrowsError(
            try DividendPaymentService().process(
                calculation,
                for: portfolio,
                stock: stock,
                processingDate: utcDate(year: 2027, month: 1, day: 7),
                in: context
            )
        ) { error in
            XCTAssertEqual(error as? DividendPaymentError, .paymentDateNotReached)
        }

        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 1_000)
    }

    @MainActor
    func testAutomaticallyBackfillsMaturedDividendAndIsIdempotent() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let startDate = utcDate(year: 2025, month: 1, day: 1)
        let exDate = utcDate(year: 2026, month: 6, day: 1)
        let paymentDate = utcDate(year: 2026, month: 6, day: 15)
        let processingDate = utcDate(year: 2026, month: 6, day: 20)
        let portfolio = Portfolio(
            context: context,
            name: "Historical",
            startingCapitalGBP: 1_000,
            startDate: startDate
        )
        let stock = makeStock(in: context)

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "USD",
            exchangeRateToGBP: Decimal(string: "0.8")!,
            executedAt: utcDate(year: 2025, month: 2, day: 1)
        )
        portfolio.cashBalanceGBP = NSDecimalNumber(value: 920)

        _ = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: exDate,
            amountPerShare: Decimal(string: "0.5")!,
            currencyCode: "USD",
            paymentDate: paymentDate,
            sourceIdentifier: "test-provider"
        )
        _ = ExchangeRate(
            context: context,
            rateDate: paymentDate,
            baseCurrencyCode: "USD",
            quoteCurrencyCode: "GBP",
            rate: Decimal(string: "0.8")!,
            sourceIdentifier: "test-provider"
        )

        let service = DividendAutoProcessingService()
        let first = try await service.processMaturedDividends(
            in: context,
            asOf: processingDate
        )

        XCTAssertEqual(first.processedCount, 1)
        XCTAssertEqual(first.alreadyProcessedCount, 0)
        XCTAssertEqual(first.noEntitlementCount, 0)

        let dividendRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        let records = try context.fetch(dividendRequest)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.sharesHeld?.decimalValue, 10)
        XCTAssertEqual(records.first?.grossAmountGBP?.decimalValue, 4)
        XCTAssertEqual(records.first?.netAmountGBP?.decimalValue, 4)
        XCTAssertEqual(records.first?.paymentDate, paymentDate)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 924)

        let second = try await service.processMaturedDividends(
            in: context,
            asOf: processingDate
        )
        XCTAssertEqual(second.processedCount, 0)
        XCTAssertEqual(second.alreadyProcessedCount, 1)
        XCTAssertEqual(try context.fetch(dividendRequest).count, 1)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 924)
    }

    @MainActor
    func testAutomaticDividendBackfillIncludesReviewedManualOpeningHolding() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolio = Portfolio(
            context: context,
            name: "Opening position",
            startingCapitalGBP: 1_000,
            startDate: utcDate(year: 2025, month: 1, day: 1)
        )
        let stock = makeStock(in: context)
        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 25,
            averageCostPerShareGBP: 8,
            openingBalanceAsOf: utcDate(year: 2025, month: 1, day: 2)
        )
        let exDate = utcDate(year: 2026, month: 6, day: 1)
        let paymentDate = utcDate(year: 2026, month: 6, day: 15)
        _ = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: exDate,
            amountPerShare: Decimal(string: "0.2")!,
            currencyCode: "USD",
            paymentDate: paymentDate,
            sourceIdentifier: "test-provider"
        )
        _ = ExchangeRate(
            context: context,
            rateDate: paymentDate,
            baseCurrencyCode: "USD",
            quoteCurrencyCode: "GBP",
            rate: Decimal(string: "0.8")!,
            sourceIdentifier: "test-provider"
        )

        let summary = try await DividendAutoProcessingService()
            .processMaturedDividends(
                in: context,
                asOf: utcDate(year: 2026, month: 6, day: 20)
            )

        XCTAssertEqual(summary.processedCount, 1)
        let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        let record = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(record.sharesHeld?.decimalValue, 25)
        XCTAssertEqual(record.grossAmountGBP?.decimalValue, 4)
    }

    @MainActor
    func testAutomaticDividendBackfillConvertsPenceWithoutFXLookup() async throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        defer { withExtendedLifetime(persistence) {} }
        let portfolio = Portfolio(
            context: context,
            name: "UK opening position",
            startingCapitalGBP: 1_000,
            startDate: utcDate(year: 2025, month: 1, day: 1)
        )
        let stock = Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBX"
        )
        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 100,
            averageCostPerShareGBP: 1,
            openingBalanceAsOf: utcDate(year: 2025, month: 1, day: 2)
        )
        _ = MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: utcDate(year: 2026, month: 6, day: 1),
            amountPerShare: 5,
            currencyCode: "GBX",
            paymentDate: utcDate(year: 2026, month: 6, day: 15),
            sourceIdentifier: "test-provider"
        )

        let summary = try await DividendAutoProcessingService()
            .processMaturedDividends(
                in: context,
                asOf: utcDate(year: 2026, month: 6, day: 20)
            )

        XCTAssertEqual(summary.processedCount, 1)
        let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        let record = try XCTUnwrap(context.fetch(request).first)
        XCTAssertEqual(record.sharesHeld?.decimalValue, 100)
        XCTAssertEqual(record.grossAmountGBP?.decimalValue, 5)
        XCTAssertEqual(record.netAmountGBP?.decimalValue, 5)
    }

    func testManualDividendUsesStockQuotedCurrencyForNonPenceStock() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = Stock(
            context: context,
            symbol: "AAPL",
            companyName: "Apple Inc.",
            exchangeCode: "NASDAQ",
            countryCode: "US",
            currencyCode: "USD"
        )

        let event = try ManualDividendService().add(
            stock: stock,
            exDate: utcDate(year: 2026, month: 12, day: 1),
            paymentDate: utcDate(year: 2026, month: 12, day: 15),
            amountPerShare: Decimal(string: "0.26")!,
            in: context
        )

        XCTAssertEqual(event.amountPerShare?.decimalValue, Decimal(string: "0.26")!)
        XCTAssertEqual(event.currencyCode, "USD")
        XCTAssertEqual(stock.manualDividendDefinition.amountUnitLabel, "USD per share")
    }

    func testManualDividendRetainsPenceDefinitionForGBXStock() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let stock = Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBX"
        )

        let event = try ManualDividendService().add(
            stock: stock,
            exDate: utcDate(year: 2026, month: 12, day: 1),
            paymentDate: utcDate(year: 2026, month: 12, day: 15),
            amountPerShare: Decimal(5),
            in: context
        )

        XCTAssertEqual(event.amountPerShare?.decimalValue, Decimal(5))
        XCTAssertEqual(event.currencyCode, CurrencyCode.gbx)
        XCTAssertEqual(stock.manualDividendDefinition.amountUnitLabel, "Pence per share")
        XCTAssertEqual(stock.manualDividendDefinition.confirmationUnit, "p")
    }

    func testPaymentDatePolicyEstimatesOnlyMissingLondonDates() {
        let exDate = utcDate(year: 2026, month: 4, day: 16)
        let reported = utcDate(year: 2026, month: 5, day: 20)
        func date(_ reported: Date?, _ exchange: String, _ lags: [Int]) -> Date? {
            DividendPaymentDatePolicy.paymentDate(
                reported: reported, exDate: exDate, exchangeCode: exchange, knownLags: lags
            )
        }

        XCTAssertEqual(date(reported, "LSE", [10]), reported)
        XCTAssertEqual(date(nil, "LSE", []), utcDate(year: 2026, month: 5, day: 16))
        XCTAssertEqual(date(nil, "AIM", [40, 34, 35]), utcDate(year: 2026, month: 5, day: 21))
        XCTAssertNil(date(nil, "NASDAQ", [30]))
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
            context: context,
            symbol: "VOD",
            companyName: "Vodafone Group",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "USD"
        )
    }

    private func makeCalculation(
        portfolio: Portfolio,
        stock: Stock
    ) -> DividendCalculation {
        DividendCalculation(
            portfolioID: portfolio.id!,
            stockID: stock.id!,
            dividendEventID: UUID(),
            exDate: utcDate(year: 2026, month: 12, day: 10),
            paymentDate: utcDate(year: 2027, month: 1, day: 8),
            currencyCode: "USD",
            amountPerShare: Decimal(string: "0.42")!,
            sharesHeld: 130,
            grossAmount: Decimal(string: "54.6")!,
            exchangeRateToGBP: Decimal(string: "1.25")!,
            grossAmountGBP: Decimal(string: "68.25")!,
            withholdingTaxGBP: Decimal(string: "6.825")!,
            taxableDividendAmountGBP: Decimal(string: "68.25")!,
            estimatedDividendTaxGBP: Decimal(string: "3.4125")!,
            netAmountGBP: Decimal(string: "58.0125")!
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
