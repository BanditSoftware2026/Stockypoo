import Foundation
import CoreData

enum PortfolioMarketValuationStatus: Equatable {
    case valued
    case stalePrice
    case missingPrice
    case missingExchangeRate
}

struct HoldingMarketValuation {
    let holdingID: UUID
    let stockID: UUID
    let symbol: String
    let companyName: String
    let quantity: Decimal
    let costBasisGBP: Decimal
    let priceDate: Date?
    let priceCurrencyCode: String?
    let pricePerShare: Decimal?
    let exchangeRateToGBP: Decimal?
    let marketValueGBP: Decimal?
    let unrealisedGainLossGBP: Decimal?
    let status: PortfolioMarketValuationStatus
    let message: String?
}

struct PortfolioMarketValuation {
    let portfolioID: UUID
    let valuationDate: Date
    let holdings: [HoldingMarketValuation]
    let skippedHoldingCount: Int

    var valuedHoldingCount: Int {
        holdings.filter {
            $0.status == .valued || $0.status == .stalePrice
        }.count
    }

    var staleHoldingCount: Int {
        holdings.filter { $0.status == .stalePrice }.count
    }

    var missingPriceCount: Int {
        holdings.filter { $0.status == .missingPrice }.count
    }

    var missingExchangeRateCount: Int {
        holdings.filter { $0.status == .missingExchangeRate }.count
    }

    var totalMarketValueGBP: Decimal {
        holdings.reduce(.zero) { total, item in
            total + (item.marketValueGBP ?? .zero)
        }
    }

    var valuedCostBasisGBP: Decimal {
        holdings.reduce(.zero) { total, item in
            guard item.marketValueGBP != nil else { return total }
            return total + item.costBasisGBP
        }
    }

    var totalUnrealisedGainLossGBP: Decimal {
        holdings.reduce(.zero) { total, item in
            total + (item.unrealisedGainLossGBP ?? .zero)
        }
    }

    var hasIncompleteValuation: Bool {
        missingPriceCount > 0 || missingExchangeRateCount > 0 || skippedHoldingCount > 0
    }
}

/// Values each current holding using its latest recorded close on or before
/// the valuation date. Foreign-currency prices use the latest recorded FX
/// rate no more than seven days old on or before that same valuation date.
/// Callers should use ExchangeRatePreparationService first to fetch missing rates.
/// Trade and split history is also limited to the valuation date. No future data is used.
/// The supplied context must be accessed on its own queue; current app callers
/// use the main-queue viewContext from SwiftUI.
struct PortfolioMarketValuationService {

    private let exchangeRateLookup = ExchangeRateLookupService()

    func calculate(
        for portfolio: Portfolio,
        asOf valuationDate: Date,
        maximumPriceAgeDays: Int = 7,
        in context: NSManagedObjectContext
    ) throws -> PortfolioMarketValuation {

        guard let portfolioID = portfolio.id else {
            throw PortfolioMarketValuationError.missingPortfolioIdentity
        }

        let request: NSFetchRequest<Holding> = Holding.fetchRequest()
        request.predicate = NSPredicate(
            format: "portfolio == %@",
            portfolio
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "quantity", ascending: false),
            NSSortDescriptor(key: "id", ascending: true)
        ]

        let currentHoldings = try context.fetch(request)
        var valuations: [HoldingMarketValuation] = []
        var skippedHoldingCount = 0
        var processedStockIDs = Set<UUID>()

        for holding in currentHoldings {
            guard
                let holdingID = holding.id,
                let stock = holding.stock,
                let stockID = stock.id
            else {
                skippedHoldingCount += 1
                continue
            }

            // A portfolio should have one Holding per stock. Avoid counting
            // duplicate legacy rows more than once in its market valuation.
            guard processedStockIDs.insert(stockID).inserted else {
                skippedHoldingCount += 1
                continue
            }

            let investmentHistory = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                asOf: valuationDate,
                in: context
            )

            // Imported/manual holdings may pre-date the transaction ledger.
            // Preserve those opening balances when no completed trades exist.
            let quantity: Decimal
            let costBasis: Decimal

            if investmentHistory.endingQuantity > .zero {
                quantity = investmentHistory.endingQuantity
                costBasis = investmentHistory.endingCostBasisGBP
            } else {
                let tradeCountRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
                tradeCountRequest.predicate = NSPredicate(
                    format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
                    portfolio,
                    stock,
                    TransactionStatus.completed.rawValue
                )
                let completedTradeCount = try context.count(for: tradeCountRequest)

                // A zero ledger balance after completed trades means the
                // position was closed; do not resurrect its stored Holding.
                guard completedTradeCount == 0 else {
                    continue
                }

                let storedQuantity = (holding.quantity ?? .zero).decimalValue
                guard storedQuantity > .zero else {
                    continue
                }

                // A migration estimate may be later than the true opening date.
                // Until the user reviews it, even today's split-adjusted quantity is uncertain.
                guard !holding.needsOpeningBalanceDateReview else {
                    skippedHoldingCount += 1
                    continue
                }

                // Only an explicit, reviewed opening date can establish when
                // a manual position existed.
                guard let openingBalanceDate = holding.openingBalanceDate else {
                    skippedHoldingCount += 1
                    continue
                }

                let valuationEnd = UTCDateBoundary.endExclusive(for: valuationDate)
                let openingBalanceEnd = UTCDateBoundary.endExclusive(for: openingBalanceDate)
                guard openingBalanceEnd <= valuationEnd else {
                    // The reviewed opening position did not yet exist on this date.
                    continue
                }

                let splitRequest: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
                splitRequest.predicate = NSPredicate(
                    format: "stock == %@ AND effectiveDate >= %@ AND effectiveDate < %@",
                    stock,
                    openingBalanceEnd as NSDate,
                    valuationEnd as NSDate
                )
                let splitEvents = try context.fetch(splitRequest)

                var splitAdjustedQuantity = storedQuantity
                for split in splitEvents {
                    let numerator = (split.numerator ?? .zero).decimalValue
                    let denominator = (split.denominator ?? .zero).decimalValue
                    guard numerator > .zero, denominator > .zero else {
                        throw RealisedGainLossError.invalidSplitRatio
                    }
                    splitAdjustedQuantity *= numerator / denominator
                }

                quantity = splitAdjustedQuantity
                costBasis = (holding.totalCostBasisGBP ?? .zero).decimalValue
            }

            guard quantity > .zero else {
                continue
            }

            let symbol = stock.symbol ?? "—"
            let companyName = stock.companyName ?? symbol

            guard let priceBar = try latestPrice(
                for: stock,
                onOrBefore: valuationDate,
                in: context
            ) else {
                valuations.append(
                    HoldingMarketValuation(
                        holdingID: holdingID,
                        stockID: stockID,
                        symbol: symbol,
                        companyName: companyName,
                        quantity: quantity,
                        costBasisGBP: costBasis,
                        priceDate: nil,
                        priceCurrencyCode: nil,
                        pricePerShare: nil,
                        exchangeRateToGBP: nil,
                        marketValueGBP: nil,
                        unrealisedGainLossGBP: nil,
                        status: .missingPrice,
                        message: "No closing price is available on or before the valuation date."
                    )
                )
                continue
            }

            let rawCurrency = priceBar.currencyCode ?? stock.currencyCode ?? CurrencyCode.gbp
            let isPence = MarketDataCurrencyCode.isPence(rawCurrency)
            let rawPrice = (priceBar.closePrice ?? .zero).decimalValue
            let price = isPence ? rawPrice / 100 : rawPrice
            let priceCurrency = isPence ? CurrencyCode.gbp : MarketDataCurrencyCode.normalized(rawCurrency)
            let priceDate = priceBar.tradingDate ?? valuationDate

            let exchangeRate: Decimal
            do {
                exchangeRate = try exchangeRateLookup.rate(
                    from: priceCurrency,
                    to: CurrencyCode.gbp,
                    on: valuationDate,
                    in: context
                )
            } catch let error as ExchangeRateLookupError {
                valuations.append(
                    HoldingMarketValuation(
                        holdingID: holdingID,
                        stockID: stockID,
                        symbol: symbol,
                        companyName: companyName,
                        quantity: quantity,
                        costBasisGBP: costBasis,
                        priceDate: priceDate,
                        priceCurrencyCode: priceCurrency,
                        pricePerShare: price,
                        exchangeRateToGBP: nil,
                        marketValueGBP: nil,
                        unrealisedGainLossGBP: nil,
                        status: .missingExchangeRate,
                        message: error.localizedDescription
                    )
                )
                continue
            }

            let marketValue = quantity * price * exchangeRate
            let unrealisedGainLoss = marketValue - costBasis
            let ageDays = calendarDayDifference(from: priceDate, to: valuationDate)
            // Crypto trades every day, so anything before yesterday is out of date.
            let allowedAgeDays = stock.londonStrategicEdgeMarket == .crypto
                ? min(maximumPriceAgeDays, 1)
                : maximumPriceAgeDays
            let isStale = ageDays > max(0, allowedAgeDays)

            valuations.append(
                HoldingMarketValuation(
                    holdingID: holdingID,
                    stockID: stockID,
                    symbol: symbol,
                    companyName: companyName,
                    quantity: quantity,
                    costBasisGBP: costBasis,
                    priceDate: priceDate,
                    priceCurrencyCode: priceCurrency,
                    pricePerShare: price,
                    exchangeRateToGBP: exchangeRate,
                    marketValueGBP: marketValue,
                    unrealisedGainLossGBP: unrealisedGainLoss,
                    status: isStale ? .stalePrice : .valued,
                    message: isStale
                        ? "The latest closing price is \(ageDays) calendar days old."
                        : nil
                )
            )
        }

        valuations.sort { $0.symbol.localizedCaseInsensitiveCompare($1.symbol) == .orderedAscending }

        return PortfolioMarketValuation(
            portfolioID: portfolioID,
            valuationDate: valuationDate,
            holdings: valuations,
            skippedHoldingCount: skippedHoldingCount
        )
    }

    private func latestPrice(
        for stock: Stock,
        onOrBefore date: Date,
        in context: NSManagedObjectContext
    ) throws -> DailyPriceBar? {
        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND tradingDate < %@ AND closePrice > 0",
            stock,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: false)
        ]
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func calendarDayDifference(from earlierDate: Date, to laterDate: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let earlier = calendar.startOfDay(for: earlierDate)
        let later = calendar.startOfDay(for: laterDate)
        return calendar.dateComponents([.day], from: earlier, to: later).day ?? 0
    }
}

enum PortfolioMarketValuationError: Error, LocalizedError, Equatable {
    case missingPortfolioIdentity

    var errorDescription: String? {
        "The portfolio does not have a valid identity."
    }
}
