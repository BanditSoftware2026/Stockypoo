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
}
