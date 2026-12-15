import Foundation
import CoreData

enum InvestmentPurchaseError: Error, LocalizedError {
    case archivedPortfolio
    case invalidQuantity
    case invalidPrice
    case invalidExchangeRate
    case insufficientCash(required: Decimal, available: Decimal)
    case missingIdentity
    case beforePortfolioStartDate

    var errorDescription: String? {
        switch self {
        case .archivedPortfolio:
            return "An archived portfolio cannot make new purchases."
        case .invalidQuantity:
            return "Enter a quantity greater than zero."
        case .invalidPrice:
            return "A valid market price is not available."
        case .invalidExchangeRate:
            return "Enter a valid exchange rate greater than zero."
        case .insufficientCash(let required, let available):
            return "This purchase requires £\(required.formatted()) but the portfolio has only £\(available.formatted()) available."
        case .missingIdentity:
            return "The portfolio or investment is missing required information."
        case .beforePortfolioStartDate:
            return "A purchase cannot be dated before the portfolio started."
        }
    }
}

struct InvestmentPurchaseResult {
    let transaction: TradeTransaction
    let holding: Holding
    let banditFeeGBP: Decimal
    let totalCostGBP: Decimal
}

/// Records a simulated buy, updates cash and the pooled holding cost basis,
/// and credits the configured transaction fee to Bandit Bank.
struct InvestmentPurchaseService {
    let banditFeeRate: Decimal?

    init(banditFeeRate: Decimal? = nil) {
        self.banditFeeRate = banditFeeRate
    }

    func purchase(
        stock: Stock,
        for portfolio: Portfolio,
        quantity: Decimal,
        pricePerShare: Decimal,
        exchangeRateToGBP: Decimal,
        marketPriceAsOf: Date,
        executedAt: Date = Date(),
        in context: NSManagedObjectContext
    ) throws -> InvestmentPurchaseResult {

        guard !portfolio.isArchived else {
            throw InvestmentPurchaseError.archivedPortfolio
        }
        guard quantity > .zero else {
            throw InvestmentPurchaseError.invalidQuantity
        }
        guard pricePerShare > .zero else {
            throw InvestmentPurchaseError.invalidPrice
        }
        guard exchangeRateToGBP > .zero else {
            throw InvestmentPurchaseError.invalidExchangeRate
        }
        if let startDate = portfolio.startDate,
           UTCDateBoundary.localCalendarDayAsUTC(for: executedAt) < UTCDateBoundary.startOfDay(for: startDate) {
            throw InvestmentPurchaseError.beforePortfolioStartDate
        }
        guard stock.id != nil, portfolio.id != nil else {
            throw InvestmentPurchaseError.missingIdentity
        }

        let transactionDate = UTCDateBoundary.localCalendarDayAsUTC(for: executedAt)
        let marketPriceDate = UTCDateBoundary.localCalendarDayAsUTC(for: marketPriceAsOf)

        let feeRate: Decimal
        if let banditFeeRate {
            feeRate = banditFeeRate
        } else {
            feeRate = try SimulationSettings.commissionRate(for: .buy, in: context)
        }
        let grossValueGBP = quantity * pricePerShare * exchangeRateToGBP
        let feeGBP = grossValueGBP * feeRate
        let totalCostGBP = grossValueGBP + feeGBP
        let cashHistory = PortfolioCashHistoryService()
        let availableCash = try cashHistory.availableCash(
            for: portfolio,
            asOf: transactionDate,
            in: context
        )

        guard totalCostGBP <= availableCash else {
            throw InvestmentPurchaseError.insufficientCash(
                required: totalCostGBP,
                available: availableCash
            )
        }

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.fetchLimit = 1
        holdingRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@",
            portfolio,
            stock
        )
        let holding = try context.fetch(holdingRequest).first
            ?? Holding(
                context: context,
                portfolio: portfolio,
                stock: stock,
                openingBalanceAsOf: transactionDate
            )

        let tradeCountRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeCountRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        let hasTradeHistory = try context.count(for: tradeCountRequest) > 0

        // Preserve manually-entered opening positions when the first ledger
        // transaction is created. Once a ledger exists, its replay is authoritative.
        let openingQuantity = (holding.quantity ?? .zero).decimalValue
        let openingCostBasis = (holding.totalCostBasisGBP ?? .zero).decimalValue

        // Capture an existing manual position before the first ledger trade.
        // Later projections can then replay it without relying on mutable totals.
        if !hasTradeHistory {
            holding.openingBalanceQuantityDecimal = NSDecimalNumber(decimal: openingQuantity)
            holding.openingBalanceCostBasisGBPDecimal = NSDecimalNumber(decimal: openingCostBasis)
        }

        let transaction = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .buy,
            quantity: quantity,
            pricePerShare: pricePerShare,
            tradeCurrencyCode: stock.currencyCode ?? "GBP",
            exchangeRateToGBP: exchangeRateToGBP,
            banditFeeGBP: feeGBP,
            executedAt: transactionDate,
            marketPriceAsOf: marketPriceDate
        )

        do {
            // Replaying after inserting the dated transaction correctly applies
            // it before or after existing sales and stock splits as appropriate.
            let updatedHistory = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )

            // A backdated buy can change the pooled cost basis of later sales.
            // Rebuild CGT records for every affected UK tax year.
            var processedTaxYears = Set<String>()
            for sale in updatedHistory.sales where sale.executedAt >= transactionDate {
                let taxYear = Self.ukTaxYear(for: sale.executedAt)
                guard processedTaxYears.insert(taxYear).inserted else { continue }
                _ = try RealisedGainLossProcessingService().process(
                    updatedHistory,
                    for: portfolio,
                    stock: stock,
                    taxYearDate: sale.executedAt,
                    in: context
                )
            }

            let newQuantity = hasTradeHistory
                ? updatedHistory.endingQuantity
                : openingQuantity + quantity
            let newCostBasis = hasTradeHistory
                ? updatedHistory.endingCostBasisGBP
                : openingCostBasis + totalCostGBP

            _ = BanditBankEntry(
                context: context,
                transactionID: transaction.id ?? UUID(),
                portfolio: portfolio,
                transactionValueGBP: grossValueGBP,
                feeRate: feeRate,
                feeAmountGBP: feeGBP,
                transaction: transaction
            )

            holding.quantity = NSDecimalNumber(decimal: newQuantity)
            holding.totalCostBasisGBP = NSDecimalNumber(decimal: newCostBasis)
            holding.averageCostPerShareGBP = NSDecimalNumber(
                decimal: newQuantity > .zero ? newCostBasis / newQuantity : .zero
            )
            holding.updatedAt = Date()

            // Rebuild current cash from the dated ledgers, then refresh any
            // existing daily snapshots affected by this historical transaction.
            let currentCash = try cashHistory.cashBalance(
                for: portfolio,
                asOf: Date(),
                in: context
            )
            portfolio.cashBalanceGBP = NSDecimalNumber(decimal: currentCash)

            try PortfolioPerformanceSnapshotService().rebuildSnapshots(
                for: portfolio,
                from: transactionDate,
                using: cashHistory,
                in: context
            )

            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        return InvestmentPurchaseResult(
            transaction: transaction,
            holding: holding,
            banditFeeGBP: feeGBP,
            totalCostGBP: totalCostGBP
        )
    }

    private static func ukTaxYear(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let taxYearStart = calendar.date(
            from: DateComponents(year: year, month: 4, day: 6)
        )!
        let startYear = date >= taxYearStart ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }
}

enum InvestmentSaleError: Error, LocalizedError {
    case archivedPortfolio
    case invalidQuantity
    case invalidPrice
    case invalidExchangeRate
    case insufficientShares(available: Decimal, requested: Decimal)
    case missingTradeHistory
    case missingIdentity

    var errorDescription: String? {
        switch self {
        case .archivedPortfolio:
            return "An archived portfolio cannot make new sales."
        case .invalidQuantity:
            return "Enter a quantity greater than zero."
        case .invalidPrice:
            return "A valid sale price is required."
        case .invalidExchangeRate:
            return "Enter a valid exchange rate greater than zero."
        case .insufficientShares(let available, let requested):
            return "You are trying to sell \(requested.formatted()) shares, but only \(available.formatted()) are held."
        case .missingTradeHistory:
            return "This holding has no completed trade history, so its sale cost basis cannot yet be calculated."
        case .missingIdentity:
            return "The portfolio or investment is missing required information."
        }
    }
}

struct InvestmentSaleResult {
    let transaction: TradeTransaction
    let holding: Holding
    let banditFeeGBP: Decimal
    let netProceedsGBP: Decimal
    let realisedSale: RealisedSaleResult
    let remainingQuantity: Decimal
    let remainingCostBasisGBP: Decimal
}

/// Records a simulated sale using split-adjusted ledger quantities and pooled
/// average cost. The original buy and split records remain unchanged.
struct InvestmentSaleService {
    let banditFeeRate: Decimal?

    init(banditFeeRate: Decimal? = nil) {
        self.banditFeeRate = banditFeeRate
    }

    func sell(
        stock: Stock,
        from portfolio: Portfolio,
        quantity: Decimal,
        pricePerShare: Decimal,
        exchangeRateToGBP: Decimal,
        marketPriceAsOf: Date,
        executedAt: Date = Date(),
        in context: NSManagedObjectContext
    ) throws -> InvestmentSaleResult {

        guard !portfolio.isArchived else {
            throw InvestmentSaleError.archivedPortfolio
        }
        guard quantity > .zero else {
            throw InvestmentSaleError.invalidQuantity
        }
        guard pricePerShare > .zero else {
            throw InvestmentSaleError.invalidPrice
        }
        guard exchangeRateToGBP > .zero else {
            throw InvestmentSaleError.invalidExchangeRate
        }
        guard stock.id != nil, portfolio.id != nil else {
            throw InvestmentSaleError.missingIdentity
        }

        let tradeCountRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeCountRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        guard try context.count(for: tradeCountRequest) > 0 else {
            throw InvestmentSaleError.missingTradeHistory
        }

        let currentHistory = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )
        guard quantity <= currentHistory.endingQuantity else {
            throw InvestmentSaleError.insufficientShares(
                available: currentHistory.endingQuantity,
                requested: quantity
            )
        }

        let feeRate: Decimal
        if let banditFeeRate {
            feeRate = banditFeeRate
        } else {
            feeRate = try SimulationSettings.commissionRate(for: .sell, in: context)
        }
        let grossValueGBP = quantity * pricePerShare * exchangeRateToGBP
        let feeGBP = grossValueGBP * feeRate
        let netProceedsGBP = grossValueGBP - feeGBP

        let transaction = TradeTransaction(
            context: context,
            portfolio: portfolio,
            stock: stock,
            tradeType: .sell,
            quantity: quantity,
            pricePerShare: pricePerShare,
            tradeCurrencyCode: stock.currencyCode ?? "GBP",
            exchangeRateToGBP: exchangeRateToGBP,
            banditFeeGBP: feeGBP,
            executedAt: executedAt,
            marketPriceAsOf: marketPriceAsOf
        )

        _ = BanditBankEntry(
            context: context,
            transactionID: transaction.id ?? UUID(),
            portfolio: portfolio,
            transactionValueGBP: grossValueGBP,
            feeRate: feeRate,
            feeAmountGBP: feeGBP,
            transaction: transaction
        )

        do {
            let updatedHistory = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )
            guard let realisedSale = updatedHistory.sales.first(where: {
                $0.transactionID == transaction.id
            }) else {
                throw RealisedGainLossError.invalidTransaction(
                    transactionID: transaction.id ?? UUID()
                )
            }

            let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
            holdingRequest.fetchLimit = 1
            holdingRequest.predicate = NSPredicate(
                format: "portfolio == %@ AND stock == %@",
                portfolio,
                stock
            )
            let holding = try context.fetch(holdingRequest).first
                ?? Holding(
                    context: context,
                    portfolio: portfolio,
                    stock: stock,
                    openingBalanceAsOf: executedAt
                )

            holding.quantity = NSDecimalNumber(decimal: updatedHistory.endingQuantity)
            holding.totalCostBasisGBP = NSDecimalNumber(
                decimal: updatedHistory.endingCostBasisGBP
            )
            holding.averageCostPerShareGBP = NSDecimalNumber(
                decimal: updatedHistory.endingQuantity > .zero
                    ? updatedHistory.endingCostBasisGBP / updatedHistory.endingQuantity
                    : .zero
            )
            holding.updatedAt = Date()

            portfolio.cashBalanceGBP = NSDecimalNumber(
                decimal: (portfolio.cashBalanceGBP ?? .zero).decimalValue + netProceedsGBP
            )

            _ = try RealisedGainLossProcessingService().process(
                updatedHistory,
                for: portfolio,
                stock: stock,
                taxYearDate: executedAt,
                in: context
            )

            try context.save()

            return InvestmentSaleResult(
                transaction: transaction,
                holding: holding,
                banditFeeGBP: feeGBP,
                netProceedsGBP: netProceedsGBP,
                realisedSale: realisedSale,
                remainingQuantity: updatedHistory.endingQuantity,
                remainingCostBasisGBP: updatedHistory.endingCostBasisGBP
            )
        } catch {
            context.rollback()
            throw error
        }
    }
}



/// Reconstructs portfolio cash from its original capital and dated cash events.
/// Trade and dividend records remain the source of truth; cashBalanceGBP is
/// maintained as the current projection for fast UI access.
struct PortfolioCashHistoryService {

    func cashBalance(
        for portfolio: Portfolio,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {
        let startingCapital = (portfolio.startingCapitalGBP ?? .zero).decimalValue
        var cash = startingCapital

        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        var tradePredicates = [
            NSPredicate(
                format: "portfolio == %@ AND statusRawValue == %@ AND executedAt <= %@",
                portfolio,
                TransactionStatus.completed.rawValue,
                date as NSDate
            )
        ]
        if let startDate = portfolio.startDate {
            tradePredicates.append(
                NSPredicate(format: "executedAt >= %@", startDate as NSDate)
            )
        }
        tradeRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: tradePredicates)

        for trade in try context.fetch(tradeRequest) {
            cash += (trade.cashChangeGBP ?? .zero).decimalValue
        }

        let dividendRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        var dividendPredicates = [
            NSPredicate(
                format: "portfolio == %@ AND paymentDate <= %@",
                portfolio,
                date as NSDate
            )
        ]
        if let startDate = portfolio.startDate {
            dividendPredicates.append(
                NSPredicate(format: "paymentDate >= %@", startDate as NSDate)
            )
        }
        dividendRequest.predicate = NSCompoundPredicate(
            andPredicateWithSubpredicates: dividendPredicates
        )

        let dividends = try context.fetch(dividendRequest)
        for dividend in dividends {
            cash += (dividend.netAmountGBP ?? .zero).decimalValue
        }

        return cash
    }

    func availableCash(
        for portfolio: Portfolio,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {
        let cash = try cashBalance(for: portfolio, asOf: date, in: context)
        let reserve = try taxReserve(for: portfolio, asOf: date, in: context)
        return cash - reserve
    }

    private func taxReserve(
        for portfolio: Portfolio,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {
        let dividendRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        dividendRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
        let dividends = try context.fetch(dividendRequest)
        let dividendDates = Dictionary(
            uniqueKeysWithValues: dividends.compactMap { record -> (UUID, Date)? in
                guard let id = record.id, let paymentDate = record.paymentDate else {
                    return nil
                }
                return (id, paymentDate)
            }
        )

        let request = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
        request.predicate = NSPredicate(format: "portfolio == %@", portfolio)

        return try context.fetch(request).reduce(Decimal.zero) { total, record in
            let eventDate = record.relatedTransaction?.executedAt
                ?? record.dividendRecordID.flatMap { dividendDates[$0] }
            guard let eventDate, eventDate <= date else { return total }
            return total + (record.estimatedTaxGBP ?? .zero).decimalValue
        }
    }
}
