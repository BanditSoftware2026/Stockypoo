import Foundation
import CoreData

enum PortfolioPerformanceSnapshotError: Error, LocalizedError, Equatable {
    case missingPortfolioIdentity

    var errorDescription: String? {
        "The portfolio does not have a valid identity."
    }
}

/// Records one portfolio valuation per UTC calendar day.
/// Re-running on the same day updates the existing snapshot.
struct PortfolioPerformanceSnapshotService {

    private let valuationService = PortfolioMarketValuationService()

    func recordSnapshot(
        for portfolio: Portfolio,
        asOf date: Date,
        cashBalanceGBP cashBalanceOverride: Decimal? = nil,
        in context: NSManagedObjectContext
    ) throws -> PortfolioPerformanceSnapshot {

        guard portfolio.id != nil else {
            throw PortfolioPerformanceSnapshotError.missingPortfolioIdentity
        }

        let snapshotDate = utcStartOfDay(for: date)
        let valuation = try valuationService.calculate(
            for: portfolio,
            asOf: date,
            in: context
        )

        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate == %@",
            portfolio,
            snapshotDate as NSDate
        )
        request.fetchLimit = 1

        let snapshot = try context.fetch(request).first
            ?? PortfolioPerformanceSnapshot(context: context)

        if snapshot.id == nil {
            snapshot.id = UUID()
        }

        let cashBalance = cashBalanceOverride
            ?? (portfolio.cashBalanceGBP ?? .zero).decimalValue
        let startingCapital = (portfolio.startingCapitalGBP ?? .zero).decimalValue
        let isComplete = !valuation.hasIncompleteValuation
        let totalValue = isComplete
            ? cashBalance + valuation.totalMarketValueGBP
            : nil

        snapshot.portfolio = portfolio
        snapshot.snapshotDate = snapshotDate
        snapshot.createdAt = date
        snapshot.cashBalanceGBP = NSDecimalNumber(decimal: cashBalance)
        snapshot.holdingsMarketValueGBP = NSDecimalNumber(
            decimal: valuation.totalMarketValueGBP
        )
        snapshot.holdingsCostBasisGBP = NSDecimalNumber(
            decimal: valuation.valuedCostBasisGBP
        )
        snapshot.unrealisedGainLossGBP = NSDecimalNumber(
            decimal: valuation.totalUnrealisedGainLossGBP
        )
        snapshot.startingCapitalGBP = NSDecimalNumber(decimal: startingCapital)
        snapshot.totalPortfolioValueGBP = totalValue.map {
            NSDecimalNumber(decimal: $0)
        }
        snapshot.totalReturnGBP = totalValue.map {
            NSDecimalNumber(decimal: $0 - startingCapital)
        }
        snapshot.totalReturnPercentage = totalValue.flatMap { value in
            guard startingCapital > .zero else { return nil }
            return NSDecimalNumber(
                decimal: (value - startingCapital) / startingCapital * 100
            )
        }
        snapshot.valuedHoldingCount = Int32(valuation.valuedHoldingCount)
        snapshot.stalePriceCount = Int32(valuation.staleHoldingCount)
        snapshot.missingPriceCount = Int32(valuation.missingPriceCount)
        snapshot.missingExchangeRateCount = Int32(
            valuation.missingExchangeRateCount
        )
        snapshot.isValuationComplete = isComplete

        return snapshot
    }

    /// Recalculates existing snapshots from the transaction date onward.
    /// The snapshot service's existing historical valuation replays holdings and splits.
    func rebuildSnapshots(
        for portfolio: Portfolio,
        from transactionDate: Date,
        using cashHistory: PortfolioCashHistoryService,
        in context: NSManagedObjectContext
    ) throws {
        let firstSnapshotDate = utcStartOfDay(for: transactionDate)
        let lastSnapshotDate = utcStartOfDay(for: Date())
        let request = NSFetchRequest<PortfolioPerformanceSnapshot>(
            entityName: "PortfolioPerformanceSnapshot"
        )
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND snapshotDate >= %@ AND snapshotDate <= %@",
            portfolio,
            firstSnapshotDate as NSDate,
            lastSnapshotDate as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "snapshotDate", ascending: true)
        ]

        for snapshot in try context.fetch(request) {
            guard let snapshotDate = snapshot.snapshotDate else { continue }
            let endOfDay = utcEndOfDay(for: snapshotDate)
            let cash = try cashHistory.cashBalance(
                for: portfolio,
                asOf: endOfDay,
                in: context
            )
            _ = try recordSnapshot(
                for: portfolio,
                asOf: endOfDay,
                cashBalanceGBP: cash,
                in: context
            )
        }
    }

    /// Records a daily snapshot for each supplied portfolio.
    /// The caller is responsible for saving the context.
    func recordSnapshots(
        for portfolios: [Portfolio],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> [PortfolioPerformanceSnapshot] {
        try portfolios.map { portfolio in
            try recordSnapshot(for: portfolio, asOf: date, in: context)
        }
    }

    private func utcEndOfDay(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start)!
            .addingTimeInterval(-1)
    }

    private func utcStartOfDay(for date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.startOfDay(for: date)
    }
}
