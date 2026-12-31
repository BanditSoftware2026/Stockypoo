import Foundation
import CoreData

enum CashAcquisitionError: Error, LocalizedError {
    case noHoldings
    case laterTrades(portfolio: String)
    case openingBalanceOnly(portfolio: String)

    var errorDescription: String? {
        switch self {
        case .noHoldings: return "No active portfolio holds this investment."
        case .laterTrades(let portfolio): return "\(portfolio) has trades after the effective date. Check the date."
        case .openingBalanceOnly(let portfolio): return "\(portfolio) holds this as an opening balance with no trades, so it cannot be sold."
        }
    }
}

/// Closes every active portfolio's holding in a company bought for cash. Each
/// holding becomes an ordinary sale with no fee, so cash, share matching and
/// capital gains tax follow the usual rules. All portfolios succeed or none do.
struct CashAcquisitionService {
    /// Marks the sales an acquisition creates, so they can be told apart and undone.
    static let sourceIdentifier = "cashAcquisition"
    /// - Parameters:
    ///   - pricePerShare: the offer price in the stock's quote currency.
    /// - Returns: the number of portfolios closed.
    @discardableResult
    func apply(to stock: Stock, pricePerShare: Decimal, exchangeRateToGBP: Decimal,
               effectiveDate: Date, in context: NSManagedObjectContext) throws -> Int {
        if context.hasChanges { try context.save() }
        let child = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        child.parent = context
        // Each sale saves the child, which pushes it into the parent unsaved.
        // Rolling the parent back is what keeps a later failure all or nothing.
        do {
            let closed = try closeHoldings(
                of: stock, pricePerShare: pricePerShare, exchangeRateToGBP: exchangeRateToGBP,
                effectiveDate: effectiveDate, in: child
            )
            try child.save()
            try context.save()
            return closed
        } catch {
            context.rollback()
            throw error
        }
    }

    private func closeHoldings(of stock: Stock, pricePerShare: Decimal, exchangeRateToGBP: Decimal,
                               effectiveDate: Date, in child: NSManagedObjectContext) throws -> Int {
        guard let stock = try child.existingObject(with: stock.objectID) as? Stock else {
            throw InvestmentSaleError.missingIdentity
        }
        let date = UTCDateBoundary.localCalendarDayAsUTC(for: effectiveDate)
        let portfolios: [Portfolio] = try child.fetch(Portfolio.fetchRequest())
        let cashHistory = PortfolioCashHistoryService()
        var closed = 0
        for portfolio in portfolios where !portfolio.isArchived {
            let name = portfolio.name ?? "A portfolio"
            let request: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
            request.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                                            portfolio, stock, TransactionStatus.completed.rawValue)
            let trades = try child.fetch(request)
            if trades.isEmpty {
                let holdings: NSFetchRequest<Holding> = Holding.fetchRequest()
                holdings.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
                if try child.fetch(holdings).contains(where: { ($0.quantity ?? .zero).decimalValue > .zero }) {
                    throw CashAcquisitionError.openingBalanceOnly(portfolio: name)
                }
                continue
            }
            let quantity = try RealisedGainLossService().calculate(for: portfolio, stock: stock, in: child).endingQuantity
            guard quantity > .zero else { continue }
            guard !trades.contains(where: { ($0.executedAt ?? .distantPast) > date }) else {
                throw CashAcquisitionError.laterTrades(portfolio: name)
            }
            let result = try InvestmentSaleService(banditFeeRate: .zero).sell(
                stock: stock, from: portfolio, quantity: quantity, pricePerShare: pricePerShare,
                exchangeRateToGBP: exchangeRateToGBP, marketPriceAsOf: effectiveDate,
                executedAt: effectiveDate, in: child
            )
            result.transaction.sourceIdentifier = Self.sourceIdentifier
            let cash = try cashHistory.currentCashBalance(for: portfolio, in: child)
            portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash)
            try PortfolioPerformanceSnapshotService().repairSnapshots(
                for: portfolio, from: date, using: cashHistory, in: child
            )
            closed += 1
        }
        guard closed > 0 else { throw CashAcquisitionError.noHoldings }
        stock.isActive = false
        return closed
    }
}