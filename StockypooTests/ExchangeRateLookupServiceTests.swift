import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class ExchangeRateLookupServiceTests: XCTestCase {

    func testReturnsOneForSameCurrencyWithoutStoredRate() throws {
        let persistence = PersistenceController(inMemory: true)
        let result = try ExchangeRateLookupService().rate(
            from: "GBP",
            to: "gbp",
            on: utcDate(year: 2026, month: 12, day: 10),
            in: persistence.container.viewContext
        )

        XCTAssertEqual(result, 1)
    }

    func testFindsMostRecentRateOnOrBeforeRequestedDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        makeRate(in: context, date: utcDate(year: 2026, month: 12, day: 1), base: "USD", quote: "GBP", value: "0.75")
        makeRate(in: context, date: utcDate(year: 2026, month: 12, day: 8), base: "USD", quote: "GBP", value: "0.80")
        makeRate(in: context, date: utcDate(year: 2026, month: 12, day: 12), base: "USD", quote: "GBP", value: "0.90")

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 10),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.80")!)
    }

    func testUsesInverseRateWhenDirectPairIsUnavailable() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        makeRate(
            in: context,
            date: utcDate(year: 2026, month: 12, day: 8),
            base: "GBP",
            quote: "USD",
            value: "1.25"
        )

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 10),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.8")!)
    }

    func testThrowsWhenNoRateExistsOnOrBeforeDate() {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        makeRate(
            in: context,
            date: utcDate(year: 2026, month: 12, day: 12),
            base: "USD",
            quote: "GBP",
            value: "0.80"
        )

        XCTAssertThrowsError(
            try ExchangeRateLookupService().rate(
                from: "USD",
                to: "GBP",
                on: utcDate(year: 2026, month: 12, day: 10),
                in: context
            )
        ) { error in
            guard let lookupError = error as? ExchangeRateLookupError else {
                return XCTFail("Expected ExchangeRateLookupError, received \(error)")
            }
            if case .rateNotFound = lookupError {
                return
            }
            XCTFail("Expected rateNotFound, received \(lookupError)")
        }
    }


    func testPrefersDirectRateWhenBothDirectionsExistOnNewestDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(year: 2026, month: 12, day: 8)

        makeRate(in: context, date: date, base: "GBP", quote: "USD", value: "1.25")
        makeRate(in: context, date: date, base: "USD", quote: "GBP", value: "0.81")

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 8),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.81")!)
    }

    func testFindsRateSavedLaterOnTheSameUTCDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let date = utcDate(year: 2026, month: 12, day: 8).addingTimeInterval(16 * 60 * 60)
        makeRate(in: context, date: date, base: "USD", quote: "GBP", value: "0.80")

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 8),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.80")!)
    }

    func testRejectsRateOlderThanMaximumAge() {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        makeRate(
            in: context,
            date: utcDate(year: 2026, month: 12, day: 1),
            base: "USD",
            quote: "GBP",
            value: "0.80"
        )

        XCTAssertThrowsError(
            try ExchangeRateLookupService(maximumAgeInDays: 7).rate(
                from: "USD",
                to: "GBP",
                on: utcDate(year: 2026, month: 12, day: 10),
                in: context
            )
        )
    }

    func testEmptyCurrencyCodeUsesInvalidCurrencyCodeError() {
        let persistence = PersistenceController(inMemory: true)

        XCTAssertThrowsError(
            try ExchangeRateLookupService().rate(
                from: "",
                to: "GBP",
                on: utcDate(year: 2026, month: 12, day: 10),
                in: persistence.container.viewContext
            )
        ) { error in
            guard let lookupError = error as? ExchangeRateLookupError else {
                return XCTFail("Expected ExchangeRateLookupError, received \\(error)")
            }
            if case .invalidCurrencyCode = lookupError {
                return
            }
            XCTFail("Expected invalidCurrencyCode, received \\(lookupError)")
        }
    }


    func testSkipsInvalidNewestRateAndUsesEarlierValidRate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        makeRate(
            in: context,
            date: utcDate(year: 2026, month: 12, day: 8),
            base: "USD",
            quote: "GBP",
            value: "0.80"
        )
        let invalidNewest = ExchangeRate(
            context: context,
            rateDate: utcDate(year: 2026, month: 12, day: 9),
            baseCurrencyCode: "USD",
            quoteCurrencyCode: "GBP",
            rate: .zero,
            sourceIdentifier: "test-provider"
        )
        invalidNewest.rate = nil

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 10),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.80")!)
    }

    func testMatchesLegacyCurrencyCodesWithWhitespaceAndLowercase() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let legacyRate = ExchangeRate(
            context: context,
            rateDate: utcDate(year: 2026, month: 12, day: 8),
            baseCurrencyCode: " usd ",
            quoteCurrencyCode: "gbp",
            rate: Decimal(string: "0.80")!,
            sourceIdentifier: "legacy-provider"
        )
        // Simulate rows written before the normalising initializer existed.
        legacyRate.baseCurrencyCode = " USD "
        legacyRate.quoteCurrencyCode = "gbp"

        let result = try ExchangeRateLookupService().rate(
            from: "USD",
            to: "GBP",
            on: utcDate(year: 2026, month: 12, day: 10),
            in: context
        )

        XCTAssertEqual(result, Decimal(string: "0.80")!)
    }

    private func makeRate(
        in context: NSManagedObjectContext,
        date: Date,
        base: String,
        quote: String,
        value: String
    ) {
        ExchangeRate(
            context: context,
            rateDate: date,
            baseCurrencyCode: base,
            quoteCurrencyCode: quote,
            rate: Decimal(string: value)!,
            sourceIdentifier: "test-provider"
        )
    }

    private func utcDate(year: Int, month: Int, day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }
}
