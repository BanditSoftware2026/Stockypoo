import Foundation
import XCTest
import CoreData
@testable import Stockypoo

final class PortfolioPerformanceSnapshotServiceTests: XCTestCase {

    func testLocalDatePickerDayConvertsToUTCDateOnlyWithoutShiftingDay() throws {
        let selectedDate = Calendar.current.date(from: DateComponents(
            year: 2026,
            month: 6,
            day: 15,
            hour: 0
        ))!
        let storedDate = UTCDateBoundary.localCalendarDayAsUTC(for: selectedDate)
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let components = utcCalendar.dateComponents(
            [.year, .month, .day, .hour],
            from: storedDate
        )

        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 6)
        XCTAssertEqual(components.day, 15)
        XCTAssertEqual(components.hour, 0)
    }

    func testPortfolioCreationNormalisesStartDateToUTCMidnight() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let suppliedDate = utcDate(2026, 12, 10, hour: 17)

        let portfolio = Portfolio(
            context: context,
            name: "UTC date test",
            startDate: suppliedDate
        )

        XCTAssertEqual(portfolio.startDate, utcDate(2026, 12, 10))
    }

    func testRecordsCompletePortfolioSnapshot() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.cashBalanceGBP = 500
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 10, costBasis: 80)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 10), close: 10)

        let snapshot = try PortfolioPerformanceSnapshotService().recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 15),
            in: context
        )

        XCTAssertEqual(snapshot.cashBalanceGBP?.decimalValue, 500)
        XCTAssertEqual(snapshot.holdingsMarketValueGBP?.decimalValue, 100)
        XCTAssertEqual(snapshot.holdingsCostBasisGBP?.decimalValue, 80)
        XCTAssertEqual(snapshot.unrealisedGainLossGBP?.decimalValue, 20)
        XCTAssertEqual(snapshot.totalPortfolioValueGBP?.decimalValue, 600)
        XCTAssertEqual(snapshot.totalReturnGBP?.decimalValue, -400)
        XCTAssertEqual(snapshot.totalReturnPercentage?.decimalValue, -40)
        XCTAssertTrue(snapshot.isValuationComplete)
        XCTAssertEqual(snapshot.valuedHoldingCount, 1)
    }

    func testUpdatesExistingSnapshotForSameUTCDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 10), close: 10)

        let service = PortfolioPerformanceSnapshotService()
        let first = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 9),
            in: context
        )
        let firstID = first.id

        portfolio.cashBalanceGBP = 900
        let second = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 17),
            in: context
        )

        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(format: "portfolio == %@", portfolio)

        XCTAssertEqual(try context.count(for: request), 1)
        XCTAssertEqual(second.id, firstID)
        XCTAssertEqual(second.createdAt, first.createdAt)
        XCTAssertEqual(second.cashBalanceGBP?.decimalValue, 900)
        XCTAssertEqual(second.totalPortfolioValueGBP?.decimalValue, 920)
    }

    func testIncompleteValuationStoresPartialValuesButNoTotalOrReturn() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.cashBalanceGBP = 500
        let stock = makeStock(in: context, symbol: "USD", currency: "USD")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1, costBasis: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 10), close: 20)

        let snapshot = try PortfolioPerformanceSnapshotService().recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertFalse(snapshot.isValuationComplete)
        XCTAssertNil(snapshot.totalPortfolioValueGBP)
        XCTAssertNil(snapshot.totalReturnGBP)
        XCTAssertNil(snapshot.totalReturnPercentage)
        XCTAssertEqual(snapshot.missingExchangeRateCount, 1)
        XCTAssertEqual(snapshot.cashBalanceGBP?.decimalValue, 500)
    }

    func testGenuineRebuildDetachesSnapshotFromDebugDeletionList() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        let stock = makeStock(in: context, symbol: "GBP", currency: "GBP")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 2, costBasis: 10)
        let date = utcDate(2026, 12, 10)
        makePrice(in: context, stock: stock, date: date, close: 12)

        let snapshot = PortfolioPerformanceSnapshot(context: context)
        let generatedID = UUID()
        snapshot.id = generatedID
        snapshot.portfolio = portfolio
        snapshot.snapshotDate = date
        snapshot.createdAt = date
        snapshot.totalPortfolioValueGBP = 1
        snapshot.isValuationComplete = true

        let key = "Stockypoo.Debug.GeneratedPerformanceSnapshotIDs"
        UserDefaults.standard.set([generatedID.uuidString], forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let rebuilt = try PortfolioPerformanceSnapshotService().recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 18),
            in: context
        )

        XCTAssertNotEqual(rebuilt.id, generatedID)
        XCTAssertFalse(
            (UserDefaults.standard.stringArray(forKey: key) ?? [])
                .contains(generatedID.uuidString)
        )
    }

    func testIncompleteRefreshDoesNotReplacePreviouslyCompleteSnapshot() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.cashBalanceGBP = 500
        let stock = makeStock(in: context, symbol: "USD", currency: "USD")
        makeHolding(in: context, portfolio: portfolio, stock: stock, quantity: 1, costBasis: 10)
        let snapshotDate = utcDate(2026, 12, 10)
        makePrice(in: context, stock: stock, date: snapshotDate, close: 20)
        makeRate(
            in: context,
            date: snapshotDate,
            base: "USD",
            quote: "GBP",
            value: "0.8"
        )

        let service = PortfolioPerformanceSnapshotService()
        let original = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 9),
            in: context
        )
        let originalTotal = try XCTUnwrap(original.totalPortfolioValueGBP?.decimalValue)
        let originalCreatedAt = try XCTUnwrap(original.createdAt)

        let rateRequest = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
        let rates = try context.fetch(rateRequest)
        rates.forEach(context.delete)

        let refreshed = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 17),
            in: context
        )

        XCTAssertTrue(refreshed.isValuationComplete)
        XCTAssertEqual(refreshed.totalPortfolioValueGBP?.decimalValue, originalTotal)
        XCTAssertEqual(refreshed.createdAt, originalCreatedAt)
    }

    func testRecordsSnapshotsForEveryPortfolio() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let first = makePortfolio(in: context)
        let second = makePortfolio(in: context)
        second.name = "Second"

        let snapshots = try PortfolioPerformanceSnapshotService().recordSnapshots(
            for: [first, second],
            asOf: utcDate(2026, 12, 10, hour: 12),
            in: context
        )

        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(
            Set(snapshots.compactMap { $0.portfolio?.id }),
            Set([first.id, second.id].compactMap { $0 })
        )
    }

    func testDoesNotCalculateReturnWhenStartingCapitalIsZero() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let portfolio = makePortfolio(in: context)
        portfolio.startingCapitalGBP = 0

        let snapshot = try PortfolioPerformanceSnapshotService().recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10),
            in: context
        )

        XCTAssertTrue(snapshot.isValuationComplete)
        XCTAssertNil(snapshot.totalReturnPercentage)
    }

    func testBackdatedPurchaseRebuildsLaterDailyCashAndValuationSnapshots() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let start = utcDate(2026, 12, 10)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = start
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 10, hour: 10)
        )
        portfolio.cashBalanceGBP = 900
        makeHolding(
            in: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            costBasis: 100
        )
        let ledgerHoldingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        ledgerHoldingRequest.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        let ledgerHolding = try XCTUnwrap(context.fetch(ledgerHoldingRequest).first)
        ledgerHolding.openingBalanceQuantityDecimal = .zero
        ledgerHolding.openingBalanceCostBasisGBPDecimal = .zero
        makePrice(in: context, stock: stock, date: start, close: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 11), close: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 12), close: 10)

        let snapshotService = PortfolioPerformanceSnapshotService()
        let beforePurchase = try snapshotService.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 23),
            in: context
        )
        let afterPurchase = try snapshotService.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 12, hour: 23),
            in: context
        )

        _ = try InvestmentPurchaseService(banditFeeRate: 0).purchase(
            stock: stock,
            for: portfolio,
            quantity: 2,
            pricePerShare: 10,
            exchangeRateToGBP: 1,
            marketPriceAsOf: utcDate(2026, 12, 11),
            executedAt: utcDate(2026, 12, 11, hour: 10),
            in: context
        )

        XCTAssertEqual(beforePurchase.cashBalanceGBP?.decimalValue, 900)
        XCTAssertEqual(beforePurchase.holdingsMarketValueGBP?.decimalValue, 100)
        XCTAssertEqual(afterPurchase.cashBalanceGBP?.decimalValue, 880)
        XCTAssertEqual(afterPurchase.holdingsMarketValueGBP?.decimalValue, 120)
        XCTAssertEqual(afterPurchase.totalPortfolioValueGBP?.decimalValue, 1_000)
        XCTAssertEqual((portfolio.cashBalanceGBP ?? .zero).decimalValue, 880)
    }

    func testBackdatedPurchaseCreatesMissingDailySnapshotsFromChangeDate() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let (portfolio, stock) = try makeGappedHistoryScenario(in: context)

        // Sparse history: only the first and last days were ever recorded,
        // so 12 December has a price bar but no snapshot.
        XCTAssertNil(try snapshotsByDay(for: portfolio, in: context)[utcDate(2026, 12, 12)])

        _ = try InvestmentPurchaseService(banditFeeRate: 0).purchase(
            stock: stock,
            for: portfolio,
            quantity: 2,
            pricePerShare: 12,
            exchangeRateToGBP: 1,
            marketPriceAsOf: utcDate(2026, 12, 12),
            executedAt: utcDate(2026, 12, 12, hour: 10),
            in: context
        )

        let byDay = try snapshotsByDay(for: portfolio, in: context)

        // Before the change date nothing is touched.
        XCTAssertEqual(byDay[utcDate(2026, 12, 10)]?.totalPortfolioValueGBP?.decimalValue, 1_000)
        XCTAssertNil(byDay[utcDate(2026, 12, 11)])

        // The purchase day is created rather than left as a gap.
        let purchaseDay = try XCTUnwrap(byDay[utcDate(2026, 12, 12)])
        XCTAssertEqual(purchaseDay.cashBalanceGBP?.decimalValue, 876)
        XCTAssertEqual(purchaseDay.holdingsMarketValueGBP?.decimalValue, 144)
        XCTAssertEqual(purchaseDay.totalPortfolioValueGBP?.decimalValue, 1_020)

        // The existing later snapshot is refreshed as before.
        let laterDay = try XCTUnwrap(byDay[utcDate(2026, 12, 13)])
        XCTAssertEqual(laterDay.cashBalanceGBP?.decimalValue, 876)
        XCTAssertEqual(laterDay.holdingsMarketValueGBP?.decimalValue, 156)
        XCTAssertEqual(laterDay.totalPortfolioValueGBP?.decimalValue, 1_032)
    }

    func testRebuildSnapshotsAloneDoesNotCreateMissingDays() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let (portfolio, stock) = try makeGappedHistoryScenario(in: context)

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 2,
            pricePerShare: 12,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 12, hour: 10)
        )

        try PortfolioPerformanceSnapshotService().rebuildSnapshots(
            for: portfolio,
            from: utcDate(2026, 12, 12),
            using: PortfolioCashHistoryService(),
            in: context
        )

        // Documents why ledger changes use repairSnapshots instead.
        let byDay = try snapshotsByDay(for: portfolio, in: context)
        XCTAssertNil(byDay[utcDate(2026, 12, 12)])
        XCTAssertEqual(byDay[utcDate(2026, 12, 13)]?.cashBalanceGBP?.decimalValue, 876)
    }

    func testBackfillsMissingDailySnapshotsFromRealPriceAndCashHistory() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let start = utcDate(2026, 12, 10)
        let end = utcDate(2026, 12, 12)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = start
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 10, hour: 10)
        )
        portfolio.cashBalanceGBP = 900
        makeHolding(
            in: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            costBasis: 100
        )
        let ledgerHoldingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        ledgerHoldingRequest.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        let ledgerHolding = try XCTUnwrap(context.fetch(ledgerHoldingRequest).first)
        ledgerHolding.openingBalanceQuantityDecimal = .zero
        ledgerHolding.openingBalanceCostBasisGBPDecimal = .zero
        makePrice(in: context, stock: stock, date: start, close: 10)
        makePrice(in: context, stock: stock, date: utcDate(2026, 12, 11), close: 11)
        makePrice(in: context, stock: stock, date: end, close: 12)

        let service = PortfolioPerformanceSnapshotService()
        let createdCount = try service.backfillMissingSnapshots(
            for: portfolio,
            asOf: end,
            using: PortfolioCashHistoryService(),
            in: context
        )

        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        request.sortDescriptors = [
            NSSortDescriptor(key: "snapshotDate", ascending: true)
        ]
        let snapshots = try context.fetch(request)

        XCTAssertEqual(createdCount, 3)
        XCTAssertEqual(snapshots.count, 3)
        XCTAssertEqual(snapshots[0].totalPortfolioValueGBP?.decimalValue, 1_000)
        XCTAssertEqual(snapshots[1].totalPortfolioValueGBP?.decimalValue, 1_010)
        XCTAssertEqual(snapshots[2].totalPortfolioValueGBP?.decimalValue, 1_020)
        XCTAssertTrue(snapshots.allSatisfy(\.isValuationComplete))

        // A previously complete snapshot can still contain a stale or
        // incorrect valuation. Backfill must repair it from the ledgers.
        snapshots[1].cashBalanceGBP = 99_000
        snapshots[1].totalPortfolioValueGBP = 99_999

        let repairedCount = try service.backfillMissingSnapshots(
            for: portfolio,
            asOf: end,
            using: PortfolioCashHistoryService(),
            in: context
        )
        XCTAssertEqual(repairedCount, 1)
        XCTAssertEqual(snapshots[1].cashBalanceGBP?.decimalValue, 900)
        XCTAssertEqual(snapshots[1].totalPortfolioValueGBP?.decimalValue, 1_010)
        XCTAssertEqual(try context.count(for: request), 3)

        let repeatedCount = try service.backfillMissingSnapshots(
            for: portfolio,
            asOf: end,
            using: PortfolioCashHistoryService(),
            in: context
        )
        XCTAssertEqual(repeatedCount, 0)
        XCTAssertEqual(try context.count(for: request), 3)
    }

    func testAdjustedReturnExcludesStartingCapitalAddedDuringPeriod() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext

        let historicalPortfolio = makePortfolio(in: context)
        historicalPortfolio.startDate = utcDate(2023, 2, 10)
        historicalPortfolio.startingCapitalGBP = 100_000

        let newPortfolio = makePortfolio(in: context)
        // Existing portfolios may use createdAt as their inception date.
        newPortfolio.startDate = nil
        newPortfolio.createdAt = utcDate(2026, 12, 10)
        newPortfolio.startingCapitalGBP = 100_000

        let baseline = PortfolioPerformancePoint(
            date: utcDate(2025, 12, 15),
            valueGBP: Decimal(string: "113817.52")!
        )
        let current = PortfolioPerformancePoint(
            date: utcDate(2026, 12, 15),
            valueGBP: 234_307.77
        )

        let result = try XCTUnwrap(
            PortfolioPerformanceAggregation().adjustedReturn(
                from: baseline,
                to: current,
                for: [historicalPortfolio, newPortfolio]
            )
        )

        XCTAssertEqual(result.amountGBP, Decimal(string: "20490.25")!)

        let weightedContribution = Decimal(100_000) * Decimal(5) / Decimal(365)
        let expectedPercentage = Decimal(string: "20490.25")!
            / (Decimal(string: "113817.52")! + weightedContribution) * 100
        XCTAssertEqual(
            NSDecimalNumber(decimal: result.percentage).doubleValue,
            NSDecimalNumber(decimal: expectedPercentage).doubleValue,
            accuracy: 0.0001
        )
    }

    func testPerformanceAggregationFiltersPortfolioAndCarriesForwardLatestSnapshot() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let firstDate = utcDate(2026, 12, 10)
        let secondDate = utcDate(2026, 12, 11)
        let thirdDate = utcDate(2026, 12, 12)

        let firstPortfolio = makePortfolio(in: context)
        firstPortfolio.name = "First"
        firstPortfolio.startDate = firstDate

        let secondPortfolio = makePortfolio(in: context)
        secondPortfolio.name = "Second"
        // This portfolio existed from the beginning, but its first stored
        // snapshot was recorded late. It must not suddenly enter the total
        // only when that first snapshot appears.
        secondPortfolio.startDate = firstDate

        let firstOpening = makeSnapshot(
            in: context,
            portfolio: firstPortfolio,
            date: firstDate,
            value: 1_000
        )
        let secondIncomplete = PortfolioPerformanceSnapshot(context: context)
        secondIncomplete.id = UUID()
        secondIncomplete.portfolio = secondPortfolio
        secondIncomplete.snapshotDate = firstDate
        secondIncomplete.createdAt = firstDate
        secondIncomplete.isValuationComplete = false

        let secondOpening = makeSnapshot(
            in: context,
            portfolio: secondPortfolio,
            date: secondDate,
            value: 500
        )
        let firstLatest = makeSnapshot(
            in: context,
            portfolio: firstPortfolio,
            date: thirdDate,
            value: 1_100
        )

        let archivedPortfolio = makePortfolio(in: context)
        archivedPortfolio.name = "Archived"
        archivedPortfolio.startDate = firstDate
        archivedPortfolio.isArchived = true
        let archivedSnapshot = makeSnapshot(
            in: context,
            portfolio: archivedPortfolio,
            date: thirdDate,
            value: 100_000
        )

        let snapshots = [firstOpening, secondIncomplete, secondOpening, firstLatest, archivedSnapshot]
        let aggregation = PortfolioPerformanceAggregation()

        let firstOnly = aggregation.points(
            for: [firstPortfolio],
            snapshots: snapshots
        )
        XCTAssertEqual(firstOnly.map(\.valueGBP), [1_000, 1_100])

        let allPortfolios = aggregation.points(
            for: [firstPortfolio, secondPortfolio],
            snapshots: snapshots
        )
        XCTAssertEqual(allPortfolios.map(\.date), [firstDate, secondDate, thirdDate])
        XCTAssertEqual(allPortfolios.map(\.valueGBP), [2_000, 1_500, 1_600])

        // Even if a caller supplies archived portfolios, combined performance
        // must include active portfolios only.
        let activeOnly = aggregation.points(
            for: [firstPortfolio, secondPortfolio, archivedPortfolio],
            snapshots: snapshots
        )
        XCTAssertEqual(activeOnly.map(\.valueGBP), [2_000, 1_500, 1_600])

        let secondOnly = aggregation.points(
            for: [secondPortfolio],
            snapshots: snapshots
        )
        XCTAssertEqual(secondOnly.map(\.date), [firstDate, secondDate])
        XCTAssertEqual(secondOnly.map(\.valueGBP), [1_000, 500])
    }

    /// 10 shares bought on the start day, daily prices 10...13, but snapshots
    /// recorded only for 10 and 13 December.
    private func makeGappedHistoryScenario(
        in context: NSManagedObjectContext
    ) throws -> (Portfolio, Stock) {
        let start = utcDate(2026, 12, 10)
        let portfolio = makePortfolio(in: context)
        portfolio.startDate = start
        let stock = makeStock(in: context, symbol: "ABC", currency: "GBP")

        _ = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: 10,
            pricePerShare: 10,
            tradeCurrencyCode: "GBP",
            exchangeRateToGBP: 1,
            banditFeeGBP: 0,
            executedAt: utcDate(2026, 12, 10, hour: 10)
        )
        portfolio.cashBalanceGBP = 900
        makeHolding(
            in: context,
            portfolio: portfolio,
            stock: stock,
            quantity: 10,
            costBasis: 100
        )
        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        let holding = try XCTUnwrap(context.fetch(holdingRequest).first)
        holding.openingBalanceQuantityDecimal = .zero
        holding.openingBalanceCostBasisGBPDecimal = .zero

        for (day, close) in [(10, 10), (11, 11), (12, 12), (13, 13)] as [(Int, Decimal)] {
            makePrice(in: context, stock: stock, date: utcDate(2026, 12, day), close: close)
        }

        let service = PortfolioPerformanceSnapshotService()
        _ = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 10, hour: 23),
            in: context
        )
        _ = try service.recordSnapshot(
            for: portfolio,
            asOf: utcDate(2026, 12, 13, hour: 23),
            in: context
        )
        return (portfolio, stock)
    }

    private func snapshotsByDay(
        for portfolio: Portfolio,
        in context: NSManagedObjectContext
    ) throws -> [Date: PortfolioPerformanceSnapshot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        var result: [Date: PortfolioPerformanceSnapshot] = [:]
        for snapshot in try context.fetch(request) {
            if let date = snapshot.snapshotDate {
                result[calendar.startOfDay(for: date)] = snapshot
            }
        }
        return result
    }

    private func makeSnapshot(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        date: Date,
        value: Decimal
    ) -> PortfolioPerformanceSnapshot {
        let snapshot = PortfolioPerformanceSnapshot(context: context)
        snapshot.id = UUID()
        snapshot.portfolio = portfolio
        snapshot.snapshotDate = date
        snapshot.createdAt = date
        snapshot.totalPortfolioValueGBP = NSDecimalNumber(decimal: value)
        snapshot.isValuationComplete = true
        return snapshot
    }

    private func makePortfolio(in context: NSManagedObjectContext) -> Portfolio {
        Portfolio(context: context, name: "Test", startingCapitalGBP: 1_000)
    }

    private func makeStock(in context: NSManagedObjectContext, symbol: String, currency: String) -> Stock {
        Stock(
            context: context,
            symbol: symbol,
            companyName: symbol + " Limited",
            exchangeCode: currency == "GBP" ? "LSE" : "NASDAQ",
            countryCode: currency == "GBP" ? "GB" : "US",
            currencyCode: currency
        )
    }

    private func makeHolding(
        in context: NSManagedObjectContext,
        portfolio: Portfolio,
        stock: Stock,
        quantity: Decimal,
        costBasis: Decimal
    ) {
        let holding = Holding(
            context: context,
            portfolio: portfolio,
            stock: stock,
            quantity: quantity,
            averageCostPerShareGBP: quantity == .zero ? .zero : costBasis / quantity
        )
        holding.totalCostBasisGBP = NSDecimalNumber(decimal: costBasis)
        holding.openingBalanceDate = utcDate(2026, 12, 10)
    }

    private func makeRate(
        in context: NSManagedObjectContext,
        date: Date,
        base: String,
        quote: String,
        value: String
    ) {
        _ = ExchangeRate(
            context: context,
            rateDate: date,
            baseCurrencyCode: base,
            quoteCurrencyCode: quote,
            rate: Decimal(string: value)!,
            sourceIdentifier: "test-provider"
        )
    }

    private func makePrice(
        in context: NSManagedObjectContext,
        stock: Stock,
        date: Date,
        close: Decimal
    ) {
        _ = DailyPriceBar(
            context: context,
            stock: stock,
            tradingDate: date,
            openPrice: close,
            highPrice: close,
            lowPrice: close,
            closePrice: close,
            currencyCode: stock.currencyCode ?? "GBP",
            sourceIdentifier: "test-provider"
        )
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour
        ))!
    }
}
