import XCTest
import CoreData
@testable import Stockypoo

final class StockListingChangeServiceTests: XCTestCase {
    private var controller: PersistenceController!
    private var context: NSManagedObjectContext { controller.container.viewContext }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    private var service: StockListingChangeService {
        StockListingChangeService(localCalendar: calendar)
    }
    private var date: Date {
        calendar.date(from: DateComponents(year: 2026, month: 6, day: 1))!
    }

    override func setUp() {
        super.setUp()
        controller = PersistenceController(inMemory: true)
    }

    func testTickerChangeCanBeUndone() throws {
        let stock = makeStock("OLD")
        stock.providerInstrumentID = "42"

        try service.changeTicker(of: stock, to: " new ", effectiveDate: date, in: context)
        XCTAssertEqual(stock.symbol, "NEW")
        XCTAssertEqual(stock.providerInstrumentID, "")
        XCTAssertEqual(stock.latestTickerChangeDate, date)

        let event = try XCTUnwrap(firstEvent())
        try service.remove(event, in: context)
        XCTAssertEqual(stock.symbol, "OLD")
        XCTAssertEqual(stock.providerInstrumentID, "42")
        XCTAssertNil(stock.latestTickerChangeDate)
    }

    func testTickerAlreadyInUseIsRefused() throws {
        let stock = makeStock("OLD")
        _ = makeStock("NEW")

        XCTAssertThrowsError(
            try service.changeTicker(of: stock, to: "NEW", effectiveDate: date, in: context)
        ) { XCTAssertEqual($0 as? StockListingChangeError, .symbolInUse) }
        XCTAssertEqual(stock.symbol, "OLD")
    }

    func testDelistingDeactivatesAndCanBeUndone() throws {
        let stock = makeStock("GONE")
        stock.isWatchlisted = true

        try service.delist(stock, effectiveDate: date, in: context)
        XCTAssertFalse(stock.isActive)
        XCTAssertTrue(stock.isDelisted)

        let event = try XCTUnwrap(firstEvent())
        try service.remove(event, in: context)
        XCTAssertTrue(stock.isActive)
        XCTAssertTrue(stock.isWatchlisted)
        XCTAssertFalse(stock.isDelisted)
    }

    private func firstEvent() throws -> StockListingEvent? {
        let request: NSFetchRequest<StockListingEvent> = StockListingEvent.fetchRequest()
        return try context.fetch(request).first
    }

    private func makeStock(_ symbol: String) -> Stock {
        Stock(context: context, symbol: symbol, companyName: "\(symbol) plc",
              exchangeCode: "LSE", countryCode: "GB", currencyCode: "GBX")
    }
}
