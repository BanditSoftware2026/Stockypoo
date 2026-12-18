import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class DividendForecastServiceTests: XCTestCase {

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
            (3, "0.10"),
            (6, "0.20"),
            (9, "0.30"),
            (12, "0.40")
        ]

        for (month, amount) in history {
            _ = makeEvent(
                in: context,
                stock: stock,
                exDate: date(2025, month, 1),
                paymentDate: date(2025, month, 15),
                amount: Decimal(string: amount)!
            )
        }

        _ = makeEvent(
            in: context,
            stock: stock,
            exDate: date(2026, 2, 20),
            paymentDate: date(2026, 3, 15),
            amount: Decimal(string: "0.50")!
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
        })
        XCTAssertFalse(estimates.contains {
            Calendar(identifier: .gregorian).component(.month, from: $0.paymentDate) == 3
        })
    }

    func testHalfYearlyForecastUsesAverageOfTwoPayments() throws {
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
        XCTAssertTrue(items.allSatisfy {
            $0.status == .estimated
                && $0.frequencyDescription == "Half-yearly"
                && $0.historicalPaymentsUsed == 2
                && $0.amountPerShare == Decimal(string: "0.30")!
                && $0.grossAmountGBP == Decimal(6)
        })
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
        amount: Decimal
    ) -> MarketDividendEvent {
        MarketDividendEvent(
            context: context,
            stock: stock,
            exDate: exDate,
            amountPerShare: amount,
            currencyCode: "GBP",
            paymentDate: paymentDate,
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
