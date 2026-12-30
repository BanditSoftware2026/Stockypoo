import CoreData
import XCTest
@testable import Stockypoo

@MainActor
final class ClearAllDataServiceTests: XCTestCase {
    private let suiteName = "ClearAllDataServiceTests"

    func testRemovesDataAndKeepsSettings() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let stock = Stock(context: context, symbol: "LLOY", companyName: "Lloyds",
                          exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBX")
        let portfolio = Portfolio(context: context, name: "Test")
        _ = TradeTransaction(context: context, portfolio: portfolio, stock: stock, tradeType: .buy,
            quantity: 10, pricePerShare: 100, tradeCurrencyCode: "GBX",
            exchangeRateToGBP: Decimal(1) / 100, banditFeeGBP: 0,
            executedAt: Date(timeIntervalSince1970: 1_767_225_600))
        try context.save()
        defaults.set(["id"], forKey: "portfolioDisplayOrder")
        defaults.set(true, forKey: "performanceHistory.rebuilt.v5.id")

        try ClearAllDataService(defaults: defaults).clearAllData(in: context)

        for name in ClearAllDataService.clearedEntityNames {
            XCTAssertEqual(try count(name, in: context), 0, name)
        }
        XCTAssertGreaterThan(try count("SimulationSettings", in: context), 0)
        XCTAssertGreaterThan(try count("TaxYearRules", in: context), 0)
        XCTAssertNil(defaults.object(forKey: "portfolioDisplayOrder"))
        XCTAssertNil(defaults.object(forKey: "performanceHistory.rebuilt.v5.id"))
    }

    func testEveryEntityIsEitherClearedOrKept() {
        let model = PersistenceController(inMemory: true).container.managedObjectModel
        XCTAssertEqual(
            Set(model.entities.compactMap(\.name)),
            Set(ClearAllDataService.clearedEntityNames + ClearAllDataService.keptEntityNames)
        )
    }

    private func count(_ entityName: String, in context: NSManagedObjectContext) throws -> Int {
        try context.count(for: NSFetchRequest<NSManagedObject>(entityName: entityName))
    }
}