import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendForecastServiceTests: XCTestCase {

    func testLondonStrategicEdgeParserPreservesDividendTypeAndFrequency() throws {
        let response: [String: Any] = [
            "dividends": [
                "status": "ok",
                "unit": "GBP",
                "rows": [
                    [
                        "ex_date": "2026-03-10",
                        "amount": NSNumber(value: 0.42),
                        "payment_date": "2026-04-10",
                        "record_date": "2026-03-11",
                        "dividend_type": "Regular",
                        "frequency": "4"
                    ]
                ]
            ],
            "splits": []
        ]

        let actions = try LondonStrategicEdgeCorporateActionsParser.parse(response)
        let dividend = try XCTUnwrap(actions.dividends.first)

        XCTAssertEqual(dividend.dividendType, "Regular")
        XCTAssertEqual(dividend.frequency, 4)
    }

    func testQuarterlyForecastUsesAverageOfFourPaymentsAndAnnouncedPaymentWins() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Income")
        let stock = makeStock(in: context)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: date(2024, 1, 1)
        )

        let history: [(Int, String)] = [
            (1, "0.10"),
            (5, "0.20"),
            (9, "0.30"),
            (12, "0.40")
        ]

        for (month, amount) in history {
            _ = makeEvent(
                in: context,
                stock: stock,
                exDate: date(2025, month, 1),
                paymentDate: date(2025, month, 15),
                amount: Decimal(string: amount)!,
                dividendType: "Regular",
                frequency: 4
            )
        }

        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 10, 5),
            paymentDate: date(2025, 10, 15),
            amount: Decimal(string: "9.00")!,
            dividendType: "Special",
            frequency: 4
        )

        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2026, 2, 20),
            paymentDate: date(2026, 3, 15),
            amount: Decimal(string: "0.50")!,
            dividendType: "Regular",
            frequency: 4
        )

        let items = try DividendForecastService().forecast(
            for: [portfolio],
            from: date(2026, 1, 1),
            months: 12,
            in: context
        )

        let announced = try XCTUnwrap(items.first { $0.status == .announced })
        let estimates = items.filter { $0.status == .estimated }

        XCTAssertEqual(announced.grossAmountGBP, Decimal(5))
        XCTAssertEqual(estimates.count, 3)
        XCTAssertTrue(estimates.allSatisfy {
            $0.amountPerShare == Decimal(string: "0.25")!
                && $0.grossAmountGBP == Decimal(string: "2.50")!
                && $0.historicalPaymentsUsed == 4
                && $0.frequencyDescription == "Quarterly"
        })
        XCTAssertFalse(estimates.contains {
            Calendar(identifier: .gregorian).component(.month, from: $0.paymentDate) == 3
        })
    }

    func testHalfYearlyForecastRepeatsTheSameSlotAmountFromTheYearBefore() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Income")
        let stock = makeStock(in: context)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 20,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: date(2024, 1, 1)
        )

        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 5, 25),
            paymentDate: date(2025, 6, 15),
            amount: Decimal(string: "0.20")!,
            dividendType: "Regular",
            frequency: 2
        )
        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 11, 25),
            paymentDate: date(2025, 12, 15),
            amount: Decimal(string: "0.40")!,
            dividendType: "Regular",
            frequency: 2
        )

        let items = try DividendForecastService().forecast(
            for: [portfolio],
            from: date(2026, 1, 1),
            months: 12,
            in: context
        )

        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items.allSatisfy {
            $0.status == .estimated
                && $0.frequencyDescription == "Half-yearly"
                && $0.historicalPaymentsUsed == 2
        })
        // Interim and final payments are often uneven, so June 2026 repeats
        // June 2025 and December 2026 repeats December 2025, not their average.
        XCTAssertEqual(
            items.map(\.amountPerShare),
            [Decimal(string: "0.20")!, Decimal(string: "0.40")!]
        )
        XCTAssertEqual(items.map(\.grossAmountGBP), [Decimal(4), Decimal(8)])
    }

    func testHalfYearlyForecastFallsBackToAverageWhenNoPaymentMatchesTheSameSlot() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Income")
        let stock = makeStock(in: context)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 20,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: date(2024, 1, 1)
        )

        // The nearest payment to 15 June 2025 is 1 April 2025: 75 days away,
        // outside the 45-day same-slot tolerance, so June 2026 uses the average.
        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 3, 10),
            paymentDate: date(2025, 4, 1),
            amount: Decimal(string: "0.20")!,
            dividendType: "Regular",
            frequency: 2
        )
        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 11, 25),
            paymentDate: date(2025, 12, 15),
            amount: Decimal(string: "0.40")!,
            dividendType: "Regular",
            frequency: 2
        )

        let items = try DividendForecastService().forecast(
            for: [portfolio],
            from: date(2026, 1, 1),
            months: 12,
            in: context
        )

        XCTAssertEqual(items.count, 2)
        // June 2026: no same-slot payment, so the average of the two samples.
        XCTAssertEqual(items[0].amountPerShare, Decimal(string: "0.30")!)
        XCTAssertEqual(items[0].grossAmountGBP, Decimal(6))
        // December 2026: matches December 2025 exactly.
        XCTAssertEqual(items[1].amountPerShare, Decimal(string: "0.40")!)
        XCTAssertEqual(items[1].grossAmountGBP, Decimal(8))
    }

    func testFrequencyFallsBackToHistoricalPaymentDatesWhenMetadataIsMissing() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = Portfolio(context: context, name: "Income")
        let stock = makeStock(in: context)

        _ = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            averageCostPerShareGBP: 5,
            openingBalanceAsOf: date(2024, 1, 1)
        )

        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 5, 25),
            paymentDate: date(2025, 6, 15),
            amount: Decimal(string: "0.20")!
        )
        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2025, 11, 25),
            paymentDate: date(2025, 12, 15),
            amount: Decimal(string: "0.40")!
        )

        let items = try DividendForecastService().forecast(
            for: [portfolio],
            from: date(2026, 1, 1),
            months: 12,
            in: context
        )

        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items.allSatisfy { $0.frequencyDescription == "Half-yearly" })
    }

    func testSaleImpactKeepsDividendsAlreadyExAndReducesLaterOnes() {
        let saleDate = Date(timeIntervalSince1970: 1_000_000)
        func item(exOffset: TimeInterval, gross: Decimal) -> DividendForecastItem {
            DividendForecastItem(
                id: UUID(), portfolioID: UUID(), portfolioName: "A", stockID: UUID(),
                symbol: "TEST", companyName: "Test",
                paymentDate: saleDate.addingTimeInterval(exOffset + 86_400),
                exDate: saleDate.addingTimeInterval(exOffset),
                sharesHeld: 100, amountPerShare: 1, currencyCode: "GBP",
                grossAmountGBP: gross, status: .estimated,
                frequencyDescription: "Quarterly", historicalPaymentsUsed: 4
            )
        }

        let impact = SaleDividendImpact(
            items: [item(exOffset: -86_400, gross: 100), item(exOffset: 86_400, gross: 100)],
            selling: 25,
            on: saleDate
        )

        XCTAssertEqual(impact.beforeGBP, 200)
        XCTAssertEqual(impact.afterGBP, 175)
        XCTAssertEqual(impact.changeGBP, -25)
    }

    private func makeStock(in context: NSManagedObjectContext) -> Stock {
        Stock(
            context: context,
            symbol: "TEST",
            companyName: "Test Company",
            exchangeCode: "LSE",
            countryCode: "GB",
            currencyCode: "GBP"
        )
    }

    private func makeEvent(
        in context: NSManagedObjectContext,
        stock: Stock,
        exDate: Date,
        paymentDate: Date,
        amount: Decimal,
        dividendType: String? = nil,
        frequency: Int? = nil
    ) -> MarketDividendEvent {
        MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: exDate,
            amountPerShare: amount,
            currencyCode: "GBP",
            paymentDate: paymentDate,
            dividendType: dividendType,
            frequency: frequency,
            sourceIdentifier: "forecast-test"
        )
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar.date(from: DateComponents(
            year: year,
            month: month,
            day: day
        ))!
    }
}
