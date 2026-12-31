import SwiftUI
import Charts
import CoreData

private enum InvestmentHistoryRange: String, CaseIterable, Identifiable, Equatable {
    case week = "1W"
    case month = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case year = "1Y"
    case all = "ALL"

    var id: String { rawValue }

    func startDate(from date: Date, earliestDate: Date) -> Date {
        switch self {
        case .week: return Calendar.current.date(byAdding: .day, value: -7, to: date) ?? earliestDate
        case .month: return Calendar.current.date(byAdding: .month, value: -1, to: date) ?? earliestDate
        case .threeMonths: return Calendar.current.date(byAdding: .month, value: -3, to: date) ?? earliestDate
        case .sixMonths: return Calendar.current.date(byAdding: .month, value: -6, to: date) ?? earliestDate
        case .year: return Calendar.current.date(byAdding: .year, value: -1, to: date) ?? earliestDate
        case .all: return earliestDate
        }
    }
}

struct InvestmentHistoryPoint: Identifiable {
    let date: Date
    let marketValueGBP: Decimal
    let investedCapitalGBP: Decimal

    var id: Date { date }

    /// Ends the series on today's valuation, so the chart agrees with the
    /// current value. Earlier days keep their own exchange rates.
    static func ending(
        _ history: [InvestmentHistoryPoint],
        with today: InvestmentHistoryPoint
    ) -> [InvestmentHistoryPoint] {
        guard !history.isEmpty else { return [] }
        return history.filter { $0.date < today.date } + [today]
    }
}

private struct InvestmentHistoryService {

    func history(
        for portfolio: Portfolio,
        stock: Stock,
        holding: Holding,
        range: InvestmentHistoryRange,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> [InvestmentHistoryPoint] {
        let priceRequest: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        priceRequest.predicate = NSPredicate(
            format: "stock == %@ AND tradingDate < %@ AND closePrice > 0",
            stock,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        priceRequest.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: true),
            NSSortDescriptor(key: "fetchedAt", ascending: false)
        ]
        let priceBars = try context.fetch(priceRequest)

        // A provider refresh or source change can leave more than one bar for
        // the same stock and UTC trading day. A chart must have one point per
        // day; otherwise Swift Charts joins same-day values with vertical spikes.
        var latestPriceBarByDay: [Date: DailyPriceBar] = [:]
        for bar in priceBars {
            guard let tradingDate = bar.tradingDate else { continue }
            let day = UTCDateBoundary.startOfDay(for: tradingDate)
            guard let existing = latestPriceBarByDay[day] else {
                latestPriceBarByDay[day] = bar
                continue
            }

            if (bar.fetchedAt ?? .distantPast) > (existing.fetchedAt ?? .distantPast) {
                latestPriceBarByDay[day] = bar
            }
        }

        guard let earliestPriceDate = latestPriceBarByDay.keys.min() else {
            return []
        }

        let startDate = UTCDateBoundary.startOfDay(
            for: range.startDate(from: date, earliestDate: earliestPriceDate)
        )
        let barsInRange = latestPriceBarByDay.keys
            .filter { $0 >= startDate }
            .sorted()
            .compactMap { day in
                latestPriceBarByDay[day].map { (day, $0) }
            }

        let fxLookup = ExchangeRateLookupService()
        let gainLossService = RealisedGainLossService()
        let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        tradeRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        let hasTradeHistory = try context.count(for: tradeRequest) > 0

        let openingDate = holding.openingBalanceDate
        let canUseOpeningBalance = !hasTradeHistory
            && !holding.needsOpeningBalanceDateReview
            && openingDate != nil
            && (holding.quantity ?? .zero).decimalValue > .zero

        let splitRequest: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        splitRequest.predicate = NSPredicate(format: "stock == %@", stock)
        splitRequest.sortDescriptors = [
            NSSortDescriptor(key: "effectiveDate", ascending: true)
        ]
        let splitEvents = canUseOpeningBalance
            ? try context.fetch(splitRequest)
            : []

        var points: [InvestmentHistoryPoint] = []

        for (tradingDate, bar) in barsInRange {
            guard
                let closePrice = bar.closePrice?.decimalValue,
                closePrice > .zero
            else {
                continue
            }

            let quantity: Decimal
            let costBasisGBP: Decimal

            if hasTradeHistory {
                let position = try gainLossService.calculate(
                    for: portfolio,
                    stock: stock,
                    asOf: tradingDate,
                    in: context
                )
                quantity = position.endingQuantity
                costBasisGBP = position.endingCostBasisGBP
            } else {
                guard
                    canUseOpeningBalance,
                    let openingDate,
                    tradingDate >= ExchangeRateLookupService.calendar.startOfDay(for: openingDate)
                else {
                    continue
                }

                let openingQuantity = (holding.quantity ?? .zero).decimalValue
                let openingCostBasis = (holding.totalCostBasisGBP ?? .zero).decimalValue
                let valuationEnd = UTCDateBoundary.endExclusive(for: tradingDate)
                var splitAdjustedQuantity = openingQuantity

                for split in splitEvents {
                    guard
                        let effectiveDate = split.effectiveDate,
                        effectiveDate >= UTCDateBoundary.endExclusive(for: openingDate),
                        effectiveDate < valuationEnd
                    else {
                        continue
                    }

                    let numerator = (split.numerator ?? .zero).decimalValue
                    let denominator = (split.denominator ?? .zero).decimalValue
                    guard numerator > .zero, denominator > .zero else {
                        continue
                    }
                    splitAdjustedQuantity *= numerator / denominator
                }

                quantity = splitAdjustedQuantity
                costBasisGBP = openingCostBasis
            }

            guard quantity > .zero else { continue }

            let rawCurrency = bar.currencyCode ?? stock.currencyCode ?? CurrencyCode.gbp
            let isPence = MarketDataCurrencyCode.isPence(rawCurrency)
            let price = isPence ? closePrice / 100 : closePrice
            let currency = isPence ? CurrencyCode.gbp : MarketDataCurrencyCode.normalized(rawCurrency)

            guard let exchangeRate = try? fxLookup.rate(
                from: currency,
                to: CurrencyCode.gbp,
                on: tradingDate,
                in: context
            ) else {
                continue
            }

            points.append(
                InvestmentHistoryPoint(
                    date: tradingDate,
                    marketValueGBP: quantity * price * exchangeRate,
                    investedCapitalGBP: costBasisGBP
                )
            )
        }

        return points
    }
}

struct InvestmentDetailView: View {

    @Environment(\.managedObjectContext) private var context
    @ObservedObject var portfolio: Portfolio
    @ObservedObject var holding: Holding
    let valuation: HoldingMarketValuation?

    @FetchRequest private var transactions: FetchedResults<TradeTransaction>
    @FetchRequest private var dividendRecords: FetchedResults<DividendRecord>

    @State private var selectedRange: InvestmentHistoryRange = .month
    @State private var recordedHistory: [InvestmentHistoryPoint] = []
    @State private var historyError: String?

    private var stock: Stock? { holding.stock }

    private var history: [InvestmentHistoryPoint] {
        guard let value = valuation?.marketValueGBP,
              let cost = valuation?.costBasisGBP else {
            return recordedHistory
        }
        return InvestmentHistoryPoint.ending(
            recordedHistory,
            with: InvestmentHistoryPoint(
                date: UTCDateBoundary.startOfDay(for: Date()),
                marketValueGBP: value,
                investedCapitalGBP: cost
            )
        )
    }

    init(
        portfolio: Portfolio,
        holding: Holding,
        valuation: HoldingMarketValuation?
    ) {
        self.portfolio = portfolio
        self.holding = holding
        self.valuation = valuation

        let stockPredicate = holding.stock.map {
            NSPredicate(format: "stock == %@", $0)
        } ?? NSPredicate(format: "stock == nil")
        let portfolioAndStock = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "portfolio == %@", portfolio),
            stockPredicate
        ])

        _transactions = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "executedAt", ascending: false)],
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                portfolioAndStock,
                NSPredicate(format: "statusRawValue == %@", TransactionStatus.completed.rawValue)
            ])
        )
        _dividendRecords = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "paymentDate", ascending: false)],
            predicate: portfolioAndStock
        )
    }

    private var quantity: Decimal {
        (valuation?.quantity ?? (holding.quantity ?? .zero).decimalValue)
    }

    private var costBasisGBP: Decimal {
        valuation?.costBasisGBP ?? (holding.totalCostBasisGBP ?? .zero).decimalValue
    }

    private var marketValueGBP: Decimal? {
        valuation?.marketValueGBP
    }

    private var unrealisedGainLossGBP: Decimal? {
        valuation?.unrealisedGainLossGBP
    }

    private var unrealisedGainLossPercentage: Decimal? {
        guard costBasisGBP > .zero, let unrealisedGainLossGBP else { return nil }
        return unrealisedGainLossGBP / costBasisGBP * 100
    }

    private var dividendIncomeGBP: Decimal {
        dividendRecords.reduce(.zero) { total, record in
            total + (record.netAmountGBP ?? .zero).decimalValue
        }
    }

    /// Short ranges need the day, or month labels repeat.
    private func dateAxisFormat(from start: Date?, to end: Date?) -> Date.FormatStyle {
        guard let start, let end, end.timeIntervalSince(start) < 100 * 24 * 60 * 60 else {
            return .dateTime.month(.abbreviated).year()
        }
        return .dateTime.day().month(.abbreviated)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                valuationHeader
                performanceChart
                holdingBreakdown
                transactionHistory
                dividendHistory
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(stock?.symbol ?? "Investment")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: selectedRange) {
            loadHistory()
        }
    }

    private var valuationHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(stock?.companyName ?? "Unknown investment")
                .font(.title2.weight(.bold))
            Text(stock?.symbol ?? "—")
                .font(.subheadline)
                .foregroundColor(.secondary)

            if let marketValueGBP {
                Text(marketValueGBP, format: .currency(code: CurrencyCode.gbp))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
            } else {
                Text("Current value unavailable")
                    .font(.title3.weight(.semibold))
            }

            if let unrealisedGainLossGBP, let unrealisedGainLossPercentage {
                HStack(spacing: 6) {
                    Image(systemName: unrealisedGainLossGBP >= .zero ? "arrow.up.right" : "arrow.down.right")
                    Text(unrealisedGainLossGBP, format: .currency(code: CurrencyCode.gbp))
                    Text(unrealisedGainLossPercentage.formatted(.number.precision(.fractionLength(2))) + "%")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundColor(unrealisedGainLossGBP >= .zero ? .green : .red)
            } else {
                Text(valuation?.message ?? "Gain or loss unavailable until the holding has a current price and exchange rate.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if valuation?.status == .stalePrice {
                Label("Using a stale market price", systemImage: "clock")
                    .font(.caption)
                    .foregroundColor(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var performanceChart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Value over time")
                .font(.headline)

            HStack(spacing: 6) {
                ForEach(InvestmentHistoryRange.allCases) { range in
                    Button {
                        selectedRange = range
                    } label: {
                        Text(range.rawValue)
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(selectedRange == range ? Color.accentColor.opacity(0.15) : Color.clear)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(selectedRange == range ? .accentColor : .secondary)
                }
            }

            if let historyError {
                Text(historyError)
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if history.isEmpty {
                EmptyPortfolioSection(
                    image: "chart.xyaxis.line",
                    title: "No price history available",
                    message: "The chart will appear when historical prices and the required exchange rates are available for dates when this investment was held."
                )
            } else {
                Chart {
                    ForEach(history) { point in
                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Market value", NSDecimalNumber(decimal: point.marketValueGBP).doubleValue),
                            series: .value("Series", "Market value")
                        )
                        .foregroundStyle(Color.accentColor)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))

                        LineMark(
                            x: .value("Date", point.date),
                            y: .value("Invested capital", NSDecimalNumber(decimal: point.investedCapitalGBP).doubleValue),
                            series: .value("Series", "Invested capital")
                        )
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    }
                }
                .frame(height: 230)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(
                            format: dateAxisFormat(
                                from: history.first?.date,
                                to: history.last?.date
                            )
                        )
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { value in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel {
                            if let amount = value.as(Double.self) {
                                Text(CompactCurrencyAxisFormatter.string(from: amount))
                            }
                        }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .accessibilityLabel("Investment market value and invested capital history")

                HStack(spacing: 16) {
                    Label("Market value", systemImage: "line.diagonal")
                        .foregroundColor(.accentColor)
                    Label("Invested capital", systemImage: "line.diagonal")
                        .foregroundColor(.secondary)
                }
                .font(.caption)

                if let first = history.first, let last = history.last {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Start")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(first.marketValueGBP, format: .currency(code: CurrencyCode.gbp))
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("Latest")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text(last.marketValueGBP, format: .currency(code: CurrencyCode.gbp))
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                }
            }

            Text("Historical values use recorded closing prices, the quantity held on each date, and that day’s exchange rates. The final point is today’s value at the latest exchange rate. Missing price or FX data is omitted.")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var assetType: AssetType {
        holding.stock?.assetType ?? .stock
    }

    private var holdingBreakdown: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Holding")
                .font(.headline)
            detailRow("\(assetType.unitNamePlural.capitalized) held", value: quantity.formattedQuantity())
            detailRow("Average cost per \(assetType.unitName)", value: ((holding.averageCostPerShareGBP ?? .zero).decimalValue).formattedPrice(currencyCode: CurrencyCode.gbp))
            detailRow("Invested capital", value: costBasisGBP.formatted(.currency(code: CurrencyCode.gbp)))
            if let marketValueGBP {
                detailRow("Current market value", value: marketValueGBP.formatted(.currency(code: CurrencyCode.gbp)))
            }
            if let unrealisedGainLossGBP {
                detailRow("Unrealised gain / loss", value: unrealisedGainLossGBP.formatted(.currency(code: CurrencyCode.gbp)))
            }
            detailRow("Dividends received", value: dividendIncomeGBP.formatted(.currency(code: CurrencyCode.gbp)))
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var transactionHistory: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Transactions").font(.headline)
                Spacer()
                Text("\(transactions.count)").font(.subheadline).foregroundColor(.secondary)
            }
            if transactions.isEmpty {
                Text("No completed transactions recorded.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(transactions, id: \.objectID) { transaction in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(transaction.tradeType == .buy ? "Bought" : "Sold")
                                .font(.subheadline.weight(.semibold))
                            Text("\((transaction.quantity ?? .zero).decimalValue.formattedQuantity()) \(assetType.unitNamePlural) · \((transaction.executedAt ?? Date()).formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text((transaction.grossValueGBP ?? .zero).decimalValue, format: .currency(code: CurrencyCode.gbp))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .padding(.vertical, 5)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var dividendHistory: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Dividends").font(.headline)
                Spacer()
                Text(dividendIncomeGBP, format: .currency(code: CurrencyCode.gbp))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.green)
            }
            if dividendRecords.isEmpty {
                Text("No dividends received yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(dividendRecords, id: \.objectID) { record in
                    HStack {
                        Text(record.paymentDate?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                            .font(.subheadline)
                        Spacer()
                        Text((record.netAmountGBP ?? .zero).decimalValue, format: .currency(code: CurrencyCode.gbp))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title).foregroundColor(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).monospacedDigit()
        }
        .font(.subheadline)
    }

    private func loadHistory() {
        guard let stock else {
            recordedHistory = []
            historyError = "This holding is not linked to an investment."
            return
        }

        do {
            recordedHistory = try InvestmentHistoryService().history(
                for: portfolio,
                stock: stock,
                holding: holding,
                range: selectedRange,
                asOf: Date(),
                in: context
            )
            historyError = nil
        } catch {
            recordedHistory = []
            historyError = error.localizedDescription
        }
    }
}
