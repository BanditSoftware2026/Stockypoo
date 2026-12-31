import SwiftUI
import Charts
import CoreData

@MainActor
struct PortfolioDetailView: View {

    @Environment(\.managedObjectContext) private var context
    @ObservedObject var portfolio: Portfolio

    @FetchRequest private var holdings: FetchedResults<Holding>
    @FetchRequest private var transactions: FetchedResults<TradeTransaction>
    @FetchRequest private var dividendRecords: FetchedResults<DividendRecord>
    @FetchRequest private var taxTransactions: FetchedResults<TaxTransaction>
    @FetchRequest private var performanceSnapshots: FetchedResults<PortfolioPerformanceSnapshot>

    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var showingEditPortfolio = false
    @State private var showingBenchmarkCatalogue = false
    @State private var showingBuyInvestment = false
    @State private var showingSellInvestment = false
    @State private var showingArchiveConfirmation = false
    @State private var marketValuation: PortfolioMarketValuation?
    @State private var marketValuationErrorMessage: String?
    @State private var realisedGainLossBreakdown: Decimal?
    @State private var isRefreshingPrices = false
    @State private var priceRefreshFailures: [String] = []

    private let currencyCode: String

    init(portfolio: Portfolio) {
        self.portfolio = portfolio
        currencyCode = portfolio.baseCurrencyCode ?? CurrencyCode.gbp

        let portfolioPredicate = NSPredicate(format: "portfolio == %@", portfolio)

        _holdings = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "updatedAt", ascending: false)
            ],
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                portfolioPredicate,
                NSPredicate(format: "quantity > 0")
            ]),
            animation: .default
        )

        _transactions = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "executedAt", ascending: false)
            ],
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                portfolioPredicate,
                NSPredicate(format: "statusRawValue == %@", TransactionStatus.completed.rawValue)
            ]),
            animation: .default
        )

        _dividendRecords = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "paymentDate", ascending: false)
            ],
            predicate: portfolioPredicate,
            animation: .default
        )

        _taxTransactions = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "taxYear", ascending: false),
                NSSortDescriptor(key: "createdAt", ascending: false)
            ],
            predicate: portfolioPredicate,
            animation: .default
        )

        _performanceSnapshots = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "snapshotDate", ascending: true)
            ],
            predicate: portfolioPredicate,
            animation: .default
        )
    }

    private var investedCostGBP: Decimal {
        holdings.reduce(Decimal.zero) { total, holding in
            total + (holding.totalCostBasisGBP ?? .zero).decimalValue
        }
    }

    private var taxPaidGBP: Decimal {
        (portfolio.taxPaidGBP ?? .zero).decimalValue
    }

    private var startingCapitalGBP: Decimal {
        (portfolio.startingCapitalGBP ?? .zero).decimalValue
    }

    private var totalDividendGrossGBP: Decimal {
        dividendRecords.reduce(Decimal.zero) { total, record in
            total + (record.grossAmountGBP ?? .zero).decimalValue
        }
    }

    private var totalDividendTaxGBP: Decimal {
        dividendRecords.reduce(Decimal.zero) { total, record in
            total
                + (record.withholdingTaxGBP ?? .zero).decimalValue
                + (record.estimatedDividendTaxGBP ?? .zero).decimalValue
        }
    }

    private var totalDividendNetGBP: Decimal {
        dividendRecords.reduce(Decimal.zero) { total, record in
            total + (record.netAmountGBP ?? .zero).decimalValue
        }
    }

    private var portfolioBookValueGBP: Decimal {
        (portfolio.cashBalanceGBP ?? .zero).decimalValue + investedCostGBP
    }

    private var bookValueChangeGBP: Decimal {
        portfolioBookValueGBP - startingCapitalGBP
    }

    private var totalRecordedRealisedGainLossGBP: Decimal {
        taxTransactions.reduce(Decimal.zero) { total, transaction in
            guard transaction.eventType == .capitalGain else { return total }
            return total + (transaction.taxableAmountGBP ?? .zero).decimalValue
        }
    }

    private var totalCapitalGainsTaxPaidGBP: Decimal {
        taxTransactions.reduce(Decimal.zero) { total, transaction in
            guard transaction.eventType == .capitalGain else { return total }
            return total + (transaction.estimatedTaxGBP ?? .zero).decimalValue
        }
    }

    private func calculateRealisedGainLossGBP() throws -> Decimal {
        var stocksByID: [UUID: Stock] = [:]

        for transaction in transactions {
            guard let stock = transaction.stock, let stockID = stock.id else {
                continue
            }
            stocksByID[stockID] = stock
        }

        return try stocksByID.values.reduce(Decimal.zero) { total, stock in
            let summary = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )
            return total + summary.totalRealisedGainLossGBP
        }
    }

    private var explainedReturnGBP: Decimal? {
        guard
            let marketValuation,
            !marketValuation.hasIncompleteValuation,
            let realisedGainLoss = realisedGainLossBreakdown
        else {
            return nil
        }

        return realisedGainLoss
            - totalCapitalGainsTaxPaidGBP
            + marketValuation.totalUnrealisedGainLossGBP
            + totalDividendNetGBP
    }

    private var totalBanditBankFeesGBP: Decimal {
        transactions.reduce(Decimal.zero) { total, transaction in
            total + (transaction.banditFeeGBP ?? .zero).decimalValue
        }
    }

    private var currentPortfolioMarketValueGBP: Decimal? {
        guard let marketValuation, !marketValuation.hasIncompleteValuation else {
            return nil
        }
        return (portfolio.cashBalanceGBP ?? .zero).decimalValue
            + marketValuation.totalMarketValueGBP
    }

    private var totalReturnGBP: Decimal? {
        guard let currentPortfolioMarketValueGBP, startingCapitalGBP > .zero else {
            return nil
        }
        return currentPortfolioMarketValueGBP - startingCapitalGBP
    }

    private var totalReturnPercentage: Decimal? {
        guard let totalReturnGBP, startingCapitalGBP > .zero else {
            return nil
        }
        return totalReturnGBP / startingCapitalGBP * 100
    }

    private func portfolioHoldingDidChange(_ notification: Notification) -> Bool {
        let changedObjects = (
            notification.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> ?? []
        )
        .union(notification.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? [])
        .union(notification.userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject> ?? [])

        return changedObjects.contains { object in
            guard let holding = object as? Holding else { return false }
            return holding.portfolio?.objectID == portfolio.objectID
        }
    }

    private func refreshPrices() {
        guard !isRefreshingPrices else { return }
        isRefreshingPrices = true
        priceRefreshFailures = []

        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { isRefreshingPrices = false; return }
            if let marketValuation {
                priceRefreshFailures = await StalePriceRefreshService().refresh(
                    marketValuation,
                    in: context
                )
            }
            refreshMarketValuation()
            isRefreshingPrices = false
            DataActivityCoordinator.shared.endActivity()
        }
    }

    private func refreshMarketValuation() {
        let valuationDate = Date()

        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { return }
            await ExchangeRatePreparationService().prepareRates(
                for: [portfolio],
                asOf: valuationDate,
                in: context
            )

            do {
                let valuation = try PortfolioMarketValuationService().calculate(
                    for: portfolio,
                    asOf: valuationDate,
                    in: context
                )
                let realisedGainLoss = try? calculateRealisedGainLossGBP()

                _ = try PortfolioPerformanceSnapshotService().recordSnapshot(
                    for: portfolio,
                    asOf: valuationDate,
                    in: context
                )

                if context.hasChanges {
                    try context.save()
                }

                marketValuation = valuation
                realisedGainLossBreakdown = realisedGainLoss
                marketValuationErrorMessage = nil
            } catch {
                marketValuation = nil
                marketValuationErrorMessage = error.localizedDescription
            }
            DataActivityCoordinator.shared.endActivity()
        }
    }

    private var taxYearSummaries: [PortfolioTaxYearSummary] {
        var summaries: [String: PortfolioTaxYearSummary] = [:]
        let dividendRecordsByID = Dictionary(
            dividendRecords.compactMap { record in
                record.id.map { ($0, record) }
            },
            uniquingKeysWith: { first, _ in first }
        )

        for transaction in taxTransactions {
            guard let year = transaction.taxYear, !year.isEmpty else { continue }

            var summary = summaries[year] ?? PortfolioTaxYearSummary(taxYear: year)
            let amount = (transaction.taxableAmountGBP ?? .zero).decimalValue
            let estimatedTax = (transaction.estimatedTaxGBP ?? .zero).decimalValue

            switch transaction.eventType {
            case .dividend:
                summary.grossDividendsGBP += amount
                summary.estimatedDividendTaxGBP += estimatedTax

                if let recordID = transaction.dividendRecordID,
                   let record = dividendRecordsByID[recordID] {
                    summary.withholdingTaxGBP += (record.withholdingTaxGBP ?? .zero).decimalValue
                }

            case .capitalGain:
                summary.realisedGainLossGBP += amount
                summary.estimatedCapitalGainsTaxGBP += estimatedTax
            }

            summaries[year] = summary
        }

        return summaries.values.sorted { $0.taxYear > $1.taxYear }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Group {
                    portfolioHeader
                    portfolioValueSection
                    summarySection
                    performanceSection
                    performanceHistorySection
                }

                Group {
                    benchmarksSection
                    holdingsSection
                    activitySection
                    dividendHistorySection
                    taxHistorySection
                    portfolioInformation
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .onAppear(perform: refreshMarketValuation)
        .onReceive(
            NotificationCenter.default.publisher(
                for: .NSManagedObjectContextObjectsDidChange,
                object: context
            )
        ) { notification in
            guard portfolioHoldingDidChange(notification) else { return }

            // Let the purchase/sale operation finish its current context
            // updates before recalculating the portfolio valuation.
            DispatchQueue.main.async {
                refreshMarketValuation()
            }
        }
        .navigationTitle(portfolio.name ?? "Portfolio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingBuyInvestment = true
                } label: {
                    Label("Buy", systemImage: "plus.circle")
                }
                .disabled(portfolio.isArchived)
                .help("Record a purchase in this portfolio")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingSellInvestment = true
                } label: {
                    Label("Sell", systemImage: "minus.circle")
                }
                .disabled(portfolio.isArchived || holdings.isEmpty)
                .help("Record a sale from this portfolio")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingEditPortfolio = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                    .help("Edit portfolio name, notes and details")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    if portfolio.isArchived {
                        Button {
                            restorePortfolio()
                        } label: {
                            Label("Restore Portfolio", systemImage: "tray.and.arrow.up")
                        }
                    } else {
                        Button(role: .destructive) {
                            showingArchiveConfirmation = true
                        } label: {
                            Label("Archive Portfolio", systemImage: "archivebox")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Portfolio actions")
                .help("More portfolio actions, including archive and restore")
            }
        }
        .sheet(
            isPresented: $showingBuyInvestment,
            onDismiss: refreshMarketValuation
        ) {
            NavigationStack {
                BuyInvestmentView(portfolio: portfolio)
                    .environment(\.managedObjectContext, context)
            }
        }
        .sheet(
            isPresented: $showingSellInvestment,
            onDismiss: refreshMarketValuation
        ) {
            NavigationStack {
                SellInvestmentView(portfolio: portfolio)
                    .environment(\.managedObjectContext, context)
            }
        }
        .sheet(isPresented: $showingBenchmarkCatalogue) {
            NavigationStack {
                MarketIndexCatalogueView(portfolio: portfolio)
                    .environment(\.managedObjectContext, context)
            }
        }
        .sheet(isPresented: $showingEditPortfolio) {
            NavigationStack {
                PortfolioEditView(portfolio: portfolio, canEditStartDate: transactions.isEmpty)
                    .environment(\.managedObjectContext, context)
            }
        }
        .alert("Archive this portfolio?", isPresented: $showingArchiveConfirmation) {
                    Button("Archive Portfolio", role: .destructive) {
                        archivePortfolio()
                    }
                    Button("Cancel", role: .cancel) { }
                } message: {
                    Text("Its holdings, trades, tax records and Bandit Bank entries will be kept. The portfolio will no longer be available for new activity.")
                }
        .alert("Unable to update portfolio", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
    }

    private var benchmarksSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Market Benchmarks")
                    .font(.headline)
                Spacer()
                Button {
                    showingBenchmarkCatalogue = true
                } label: {
                    Label("Manage", systemImage: "slider.horizontal.3")
                        .font(.subheadline)
                }
                .disabled(portfolio.isArchived)
            }

            let benchmarks = (portfolio.benchmarks as? Set<PortfolioBenchmark> ?? [])
                .sorted { ($0.marketIndex?.name ?? "") < ($1.marketIndex?.name ?? "") }

            if benchmarks.isEmpty {
                Text("Add an index such as the FTSE 100 or S&P 500 to compare its performance with this portfolio.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(benchmarks, id: \.objectID) { benchmark in
                    let index = benchmark.marketIndex
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(index?.name ?? "Market Index")
                                .font(.subheadline.weight(.semibold))
                            Text("\(index?.symbol ?? "") · \(index?.currencyCode ?? "") · \(index?.providerReturnType.title ?? IndexReturnType.price.title)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(benchmarkDataAvailability(for: index))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    if benchmark.objectID != benchmarks.last?.objectID {
                        Divider()
                    }
                }
            }

            Text("Index returns will be shown separately from portfolio returns. Total return will only be used when the provider supplies a genuine reinvested-dividend series.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func benchmarkDataAvailability(for index: MarketIndex?) -> String {
        guard let index else { return "Index unavailable" }

        let bars = (index.priceBars?.allObjects as? [IndexPriceBar] ?? [])
            .filter {
                $0.returnType == index.providerReturnType
                    && $0.sourceIdentifier == "london-strategic-edge"
                    && $0.tradingDate != nil
                    && $0.indexValue != nil
            }
            .sorted {
                ($0.tradingDate ?? .distantPast) < ($1.tradingDate ?? .distantPast)
            }

        guard let last = bars.last?.tradingDate else {
            return "No price history imported"
        }

        let count = bars.count
        let latestDate = last.formatted(date: .abbreviated, time: .omitted)
        return "History available · \(count) observations\nLatest: \(latestDate)"
    }

    private var portfolioHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "chart.pie.fill")
                    .font(.title2)
                    .foregroundColor(.accentColor)

                Text(portfolio.name ?? "Untitled Portfolio")
                    .font(.title2)
                    .fontWeight(.bold)

                Spacer()

                if portfolio.isArchived {
                    Text("ARCHIVED")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(Capsule())
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "calendar")
                    .foregroundColor(.secondary)
                Text("Simulation started")
                    .foregroundColor(.secondary)
                Text(
                    (portfolio.startDate ?? portfolio.createdAt ?? Date())
                        .formatted(date: .long, time: .omitted)
                )
                .fontWeight(.medium)
            }
            .font(.footnote)

            if let notes = portfolio.notes, !notes.isEmpty {
                Text(notes)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var portfolioValueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TOTAL PORTFOLIO VALUE")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)
                .tracking(0.8)

            if let currentPortfolioMarketValueGBP {
                Text(currentPortfolioMarketValueGBP, format: .currency(code: CurrencyCode.gbp))
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .contentTransition(.numericText())

                if let totalReturnGBP, let totalReturnPercentage {
                    HStack(spacing: 6) {
                        Image(systemName: totalReturnGBP >= .zero ? "arrow.up.right" : "arrow.down.right")
                        Text("\(totalReturnGBP.formatted(.currency(code: CurrencyCode.gbp))) (\(totalReturnPercentage.formatted(.number.precision(.fractionLength(2))))%)")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(totalReturnGBP >= .zero ? .green : .red)
                } else {
                    Text("Compared with starting capital of \(startingCapitalGBP.formatted(.currency(code: CurrencyCode.gbp)))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                Text("Incomplete valuation")
                    .font(.title2.weight(.semibold))
                Text("Some investments could not be valued because market prices or exchange rates are missing, or a holding record needs attention.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Available cash")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(portfolio.availableCashGBP, format: .currency(code: CurrencyCode.gbp))
                        .font(.subheadline.weight(.semibold))
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Text("Investments")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(
                        marketValuation?.totalMarketValueGBP ?? .zero,
                        format: .currency(code: CurrencyCode.gbp)
                    )
                    .font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var summarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Portfolio summary")
                .font(.headline)

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                spacing: 12
            ) {
                SummaryMetric(
                    title: "Available cash",
                    value: portfolio.availableCashGBP,
                    currencyCode: currencyCode,
                    symbol: "banknote"
                )

                SummaryMetric(
                    title: "Invested cost",
                    value: investedCostGBP,
                    currencyCode: currencyCode,
                    symbol: "chart.line.uptrend.xyaxis"
                )

                SummaryMetric(
                    title: "Tax paid",
                    value: taxPaidGBP,
                    currencyCode: currencyCode,
                    symbol: "building.columns"
                )

                SummaryMetric(
                    title: "Starting capital",
                    value: startingCapitalGBP,
                    currencyCode: currencyCode,
                    symbol: "flag"
                )
            }

            Text("Invested cost is the recorded cost basis of your holdings. Portfolio value includes available cash and the current market value of your investments.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var performanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Performance overview")
                    .font(.headline)

                Spacer()

                Button {
                    refreshPrices()
                } label: {
                    Label(
                        isRefreshingPrices ? "Refreshing…" : "Refresh",
                        systemImage: "arrow.clockwise"
                    )
                    .font(.caption)
                }
                .disabled(isRefreshingPrices)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible())],
                spacing: 12
            ) {
                SummaryMetric(
                    title: "Portfolio book value",
                    value: portfolioBookValueGBP,
                    currencyCode: CurrencyCode.gbp,
                    symbol: "chart.pie"
                )

                SummaryMetric(
                    title: "Change from starting capital",
                    value: bookValueChangeGBP,
                    currencyCode: CurrencyCode.gbp,
                    symbol: bookValueChangeGBP >= .zero ? "arrow.up.right" : "arrow.down.right"
                )

                SummaryMetric(
                    title: "Tax-recorded realised gain / loss",
                    value: totalRecordedRealisedGainLossGBP,
                    currencyCode: CurrencyCode.gbp,
                    symbol: "arrow.left.arrow.right"
                )

                SummaryMetric(
                    title: "Net dividends received",
                    value: totalDividendNetGBP,
                    currencyCode: CurrencyCode.gbp,
                    symbol: "sterlingsign.circle"
                )
            }

            if let marketValuation {
                Divider()

                InformationRow(
                    title: marketValuation.hasIncompleteValuation
                        ? "Valued holdings (partial)"
                        : "Holdings market value",
                    value: marketValuation.totalMarketValueGBP.formatted(.currency(code: CurrencyCode.gbp))
                )

                InformationRow(
                    title: "Unrealised gain / loss",
                    value: marketValuation.totalUnrealisedGainLossGBP.formatted(.currency(code: CurrencyCode.gbp))
                )

                if let totalReturnGBP, let totalReturnPercentage {
                    InformationRow(
                        title: "Total return",
                        value: "\(totalReturnGBP.formatted(.currency(code: CurrencyCode.gbp))) (\(totalReturnPercentage.formatted(.number.precision(.fractionLength(2))))%)"
                    )
                } else {
                    InformationRow(
                        title: "Total return",
                        value: "Unavailable"
                    )
                }

                if marketValuation.staleHoldingCount > 0
                    || marketValuation.missingPriceCount > 0
                    || marketValuation.missingExchangeRateCount > 0 {
                    Text(valuationCoverageMessage(for: marketValuation))
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !priceRefreshFailures.isEmpty {
                    Text("Price refresh failed. " + priceRefreshFailures.joined(separator: " "))
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Market value uses the latest recorded closing price on or before today. Foreign-currency holdings use the latest available GBP exchange rate. Total return is shown only when every holding can be valued; it compares cash plus market value with starting capital. Realised gains and dividends are already reflected in cash and are not added again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let marketValuationErrorMessage {
                Text("Market valuation could not be calculated: \(marketValuationErrorMessage)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Market valuation is being calculated.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Divider()

                Text("Return breakdown")
                    .font(.subheadline)
                    .fontWeight(.semibold)

                InformationRow(
                    title: "Realised gains / losses",
                    value: realisedGainLossBreakdown?
                        .formatted(.currency(code: CurrencyCode.gbp)) ?? "Unavailable"
                )

                InformationRow(
                    title: "Capital gains tax paid / refunded",
                    value: (-totalCapitalGainsTaxPaidGBP).formatted(.currency(code: CurrencyCode.gbp))
                )

                InformationRow(
                    title: "Unrealised gains / losses",
                    value: marketValuation.map { valuation in
                        valuation.hasIncompleteValuation
                            ? "Incomplete valuation"
                            : valuation.totalUnrealisedGainLossGBP.formatted(.currency(code: CurrencyCode.gbp))
                    } ?? "Unavailable"
                )

                InformationRow(
                    title: "Net dividends received",
                    value: totalDividendNetGBP.formatted(.currency(code: CurrencyCode.gbp))
                )

                InformationRow(
                    title: "Explained return",
                    value: explainedReturnGBP?
                        .formatted(.currency(code: CurrencyCode.gbp)) ?? "Unavailable"
                )

                InformationRow(
                    title: "Bandit Bank fees (shown separately)",
                    value: totalBanditBankFeesGBP.formatted(.currency(code: CurrencyCode.gbp))
                )

                Text("Explained return is realised gains or losses, less capital gains tax paid, plus unrealised gains or losses and net dividends. Trading fees are already included in the realised and unrealised calculations, so they are shown separately for visibility and are not deducted again. An incomplete market valuation prevents a complete explained-return figure.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Book value uses cash plus the recorded cost basis of current holdings. It excludes unrealised market gains or losses. Realised gains are shown separately for information and are already reflected in cash; they are not added again.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var completePerformanceSnapshots: [PortfolioPerformanceSnapshot] {
        performanceSnapshots.filter {
            $0.isValuationComplete && $0.totalPortfolioValueGBP != nil
        }
    }

    private var incompletePerformanceSnapshotCount: Int {
        performanceSnapshots.filter { !$0.isValuationComplete }.count
    }

    private var stalePerformanceSnapshotCount: Int {
        performanceSnapshots.filter { $0.stalePriceCount > 0 }.count
    }

    private var performanceHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Performance history")
                .font(.headline)

            if completePerformanceSnapshots.isEmpty {
                EmptyPortfolioSection(
                    image: "chart.xyaxis.line",
                    title: "No complete history yet",
                    message: performanceSnapshots.isEmpty
                        ? "Daily portfolio valuations will build this chart over time."
                        : "Snapshots exist, but none has a complete market valuation yet. Check missing prices and exchange rates."
                )
            } else {
                Chart {
                    RuleMark(
                        y: .value("Starting capital", NSDecimalNumber(decimal: startingCapitalGBP).doubleValue)
                    )
                    .foregroundStyle(.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))

                    ForEach(completePerformanceSnapshots, id: \.objectID) { snapshot in
                        if let value = snapshot.totalPortfolioValueGBP,
                           let date = snapshot.snapshotDate ?? snapshot.createdAt {
                            LineMark(
                                x: .value("Date", date),
                                y: .value("Portfolio value", value.doubleValue)
                            )
                            .interpolationMethod(.linear)
                        }
                    }

                    if completePerformanceSnapshots.count <= 60 {
                        ForEach(completePerformanceSnapshots, id: \.objectID) { snapshot in
                            if let value = snapshot.totalPortfolioValueGBP,
                               let date = snapshot.snapshotDate ?? snapshot.createdAt {
                                PointMark(
                                    x: .value("Date", date),
                                    y: .value("Portfolio value", value.doubleValue)
                                )
                            }
                        }
                    }
                }
                .frame(height: 230)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisTick()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).year())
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
                .accessibilityLabel("Portfolio value history")
                .accessibilityHint("Shows complete daily portfolio valuations and a starting capital reference line.")

                HStack(spacing: 14) {
                    Label("Portfolio value", systemImage: "line.diagonal")
                        .foregroundColor(.accentColor)
                    Label("Starting capital", systemImage: "minus")
                        .foregroundColor(.secondary)
                }
                .font(.caption)

                if incompletePerformanceSnapshotCount > 0 {
                    Text("\(incompletePerformanceSnapshotCount) daily snapshot(s) excluded because prices or exchange rates were missing.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if stalePerformanceSnapshotCount > 0 {
                    Text("\(stalePerformanceSnapshotCount) snapshot(s) used at least one stale market price.")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("The chart uses complete recorded snapshots only. Stale-price snapshots remain visible but are flagged; days with missing prices or exchange rates are excluded.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func valuationCoverageMessage(
        for valuation: PortfolioMarketValuation
    ) -> String {
        var issues: [String] = []

        if valuation.staleHoldingCount > 0 {
            issues.append("\(valuation.staleHoldingCount) stale price(s)")
        }
        if valuation.missingPriceCount > 0 {
            issues.append("\(valuation.missingPriceCount) missing price(s)")
        }
        if valuation.missingExchangeRateCount > 0 {
            issues.append("\(valuation.missingExchangeRateCount) missing exchange rate(s)")
        }

        let consequence = valuation.hasIncompleteValuation
            ? "Total return is withheld until all holdings have usable prices and exchange rates."
            : "Total return is provisional until stale prices are refreshed."
        let symbols = valuation.holdings
            .filter { $0.status != .valued }
            .map(\.symbol)
            .sorted()
            .joined(separator: ", ")
        return "Valuation coverage: " + issues.joined(separator: ", ")
            + " (" + symbols + "). " + consequence
    }

    private var holdingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Holdings")
                    .font(.headline)

                Spacer()

                Text("\(holdings.count)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if holdings.isEmpty {
                EmptyPortfolioSection(
                    image: "briefcase",
                    title: "No investments yet",
                    message: "When you simulate your first purchase, it will appear here."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(holdings, id: \.objectID) { holding in
                        NavigationLink {
                            InvestmentDetailView(
                                portfolio: portfolio,
                                holding: holding,
                                valuation: marketValuation?.holdings.first {
                                    $0.holdingID == holding.id
                                }
                            )
                            .environment(\.managedObjectContext, context)
                        } label: {
                            HoldingDetailRow(
                                holding: holding,
                                currencyCode: currencyCode,
                                valuation: marketValuation?.holdings.first {
                                    $0.holdingID == holding.id
                                }
                            )
                        }
                        .buttonStyle(.plain)

                        if holding.objectID != holdings.last?.objectID {
                            Divider()
                                .padding(.leading, 52)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent activity")
                    .font(.headline)

                Spacer()

                Text("\(transactions.count) trades")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if transactions.isEmpty {
                EmptyPortfolioSection(
                    image: "clock",
                    title: "No activity yet",
                    message: "Simulated purchases and sales will be recorded here."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(transactions.prefix(5)), id: \.objectID) { transaction in
                        TransactionDetailRow(
                            transaction: transaction,
                            currencyCode: currencyCode
                        )

                        if transaction.objectID != transactions.prefix(5).last?.objectID {
                            Divider()
                                .padding(.leading, 52)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var dividendHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Dividend income")
                    .font(.headline)

                Spacer()

                Text("\(dividendRecords.count) payments")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if dividendRecords.isEmpty {
                EmptyPortfolioSection(
                    image: "sterlingsign.circle",
                    title: "No dividends received",
                    message: "Dividend payments credited to this portfolio will appear here."
                )
            } else {
                VStack(spacing: 0) {
                    VStack(spacing: 8) {
                        DividendSummaryRow(
                            title: "Gross dividends",
                            amount: totalDividendGrossGBP,
                            currencyCode: CurrencyCode.gbp
                        )
                        DividendSummaryRow(
                            title: "Tax deducted",
                            amount: totalDividendTaxGBP,
                            currencyCode: CurrencyCode.gbp
                        )
                        Divider()
                        DividendSummaryRow(
                            title: "Net income received",
                            amount: totalDividendNetGBP,
                            currencyCode: CurrencyCode.gbp,
                            isEmphasized: true
                        )
                    }
                    .padding(14)

                    Divider()

                    ForEach(dividendRecords, id: \.objectID) { record in
                        DividendPaymentDetailRow(record: record)

                        if record.objectID != dividendRecords.last?.objectID {
                            Divider()
                                .padding(.leading, 52)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var taxHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tax history")
                    .font(.headline)

                Spacer()

                Text("\(taxTransactions.count) tax events")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            if taxTransactions.isEmpty {
                EmptyPortfolioSection(
                    image: "doc.text",
                    title: "No tax history yet",
                    message: "Estimated tax events from dividends and realised investment gains or losses will appear here."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(taxYearSummaries, id: \.taxYear) { summary in
                        PortfolioTaxYearRow(summary: summary)

                        if summary.taxYear != taxYearSummaries.last?.taxYear {
                            Divider()
                                .padding(.horizontal, 14)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))

                Text("Figures are simulated estimates, not a calculation of real-world tax liability. Dividend withholding is shown separately from estimated tax.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var portfolioInformation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Portfolio information")
                .font(.headline)

            InformationRow(
                title: "Base currency",
                value: currencyCode
            )

            InformationRow(
                title: "Created",
                value: (portfolio.createdAt ?? Date())
                    .formatted(date: .abbreviated, time: .omitted)
            )

            InformationRow(
                title: "Simulation start",
                value: (portfolio.startDate ?? portfolio.createdAt ?? Date())
                    .formatted(date: .abbreviated, time: .omitted)
            )
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func archivePortfolio() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            portfolio.archive()
            try context.save()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func restorePortfolio() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            portfolio.restoreFromArchive()
            try context.save()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

private struct SummaryMetric: View {

    let title: String
    let value: Decimal
    let currencyCode: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundColor(.accentColor)

            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)

            Text(value, format: .currency(code: currencyCode))
                .font(.title3)
                .fontWeight(.semibold)
                .monospacedDigit()
                .minimumScaleFactor(0.75)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct HoldingDetailRow: View {

    let holding: Holding
    let currencyCode: String
    let valuation: HoldingMarketValuation?

    private var quantity: Decimal {
        valuation?.quantity ?? (holding.quantity ?? .zero).decimalValue
    }

    private var costBasis: Decimal {
        valuation?.costBasisGBP ?? (holding.totalCostBasisGBP ?? .zero).decimalValue
    }

    private var averageCost: Decimal {
        (holding.averageCostPerShareGBP ?? .zero).decimalValue
    }

    private var gainLossPercentage: Decimal? {
        guard costBasis > .zero, let gainLoss = valuation?.unrealisedGainLossGBP else {
            return nil
        }
        return gainLoss / costBasis * 100
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.title3)
                .foregroundColor(.accentColor)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 4) {
                Text(holding.stock?.companyName ?? "Unknown investment")
                    .font(.subheadline)
                    .fontWeight(.semibold)

                Text(holding.stock?.symbol ?? "—")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("\(quantity.formattedQuantity()) \((holding.stock?.assetType ?? .stock).unitNamePlural) · Avg. cost \(averageCost.formattedPrice(currencyCode: currencyCode))")
                    .font(.caption)
                    .foregroundColor(.secondary)

                if let gainLoss = valuation?.unrealisedGainLossGBP {
                    HStack(spacing: 4) {
                        Text(gainLoss >= .zero ? "Gain" : "Loss")
                        Text(gainLoss, format: .currency(code: CurrencyCode.gbp))
                        if let gainLossPercentage {
                            Text("· \(gainLossPercentage.formatted(.number.precision(.fractionLength(2))))%")
                        }
                    }
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(gainLoss >= .zero ? .green : .red)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                Text(
                    valuation?.marketValueGBP ?? costBasis,
                    format: .currency(code: currencyCode)
                )
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()

                if valuation?.marketValueGBP == nil {
                    Text("Cost basis")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows investment value history, performance, transactions and dividends.")
    }
}

private struct TransactionDetailRow: View {

    let transaction: TradeTransaction
    let currencyCode: String

    private var isBuy: Bool {
        transaction.tradeType == .buy
    }

    private var quantity: Decimal {
        (transaction.quantity ?? .zero).decimalValue
    }

    private var grossValue: Decimal {
        (transaction.grossValueGBP ?? .zero).decimalValue
    }

    private var fee: Decimal {
        (transaction.banditFeeGBP ?? .zero).decimalValue
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isBuy ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill")
                .font(.title2)
                .foregroundColor(isBuy ? .blue : .orange)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("\(isBuy ? "Bought" : "Sold") \(transaction.stock?.symbol ?? "investment")")
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    if transaction.sourceIdentifier == CashAcquisitionService.sourceIdentifier {
                        Text("MANUAL")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }

                Text("\(quantity.formattedQuantity()) \((transaction.stock?.assetType ?? .stock).unitNamePlural) · \((transaction.executedAt ?? Date()).formatted(date: .abbreviated, time: .omitted))")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("Bandit Bank fee: \(fee.formatted(.currency(code: currencyCode)))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            Text(grossValue, format: .currency(code: currencyCode))
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
        .padding(.vertical, 12)
    }
}

struct EmptyPortfolioSection: View {

    let image: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: image)
                .font(.title)
                .foregroundColor(.secondary)

            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)

            Text(message)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct DividendSummaryRow: View {

    let title: String
    let amount: Decimal
    let currencyCode: String
    var isEmphasized = false

    var body: some View {
        HStack {
            Text(title)
                .font(isEmphasized ? .subheadline : .caption)
                .fontWeight(isEmphasized ? .semibold : .regular)
                .foregroundColor(isEmphasized ? .primary : .secondary)

            Spacer()

            Text(amount, format: .currency(code: currencyCode))
                .font(isEmphasized ? .headline : .subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }
}

private struct DividendPaymentDetailRow: View {

    let record: DividendRecord

    @Environment(\.managedObjectContext) private var context

    /// True when the credited date did not come from the data provider.
    private var isDateEstimated: Bool {
        guard let eventID = record.dividendEventID else { return false }
        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
        request.fetchLimit = 1
        guard let event = try? context.fetch(request).first else { return false }
        return event.paymentDate != record.paymentDate
    }

    private var isManualDividend: Bool {
        guard let eventID = record.dividendEventID else { return false }
        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
        return (try? context.fetch(request).first?.sourceIdentifier) == ManualDividendService.sourceIdentifier
    }

    private var netAmount: Decimal {
        (record.netAmountGBP ?? .zero).decimalValue
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sterlingsign.circle.fill")
                .font(.title2)
                .foregroundColor(.green)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(record.stock?.symbol ?? "Dividend")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    if isManualDividend {
                        Text("MANUAL")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }

                Text((record.paymentDate?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                     + (isDateEstimated ? " (estimated)" : ""))
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text("Gross \((record.grossAmountGBP ?? .zero).decimalValue.formatted(.currency(code: CurrencyCode.gbp))) · Tax \(((record.withholdingTaxGBP ?? .zero).decimalValue + (record.estimatedDividendTaxGBP ?? .zero).decimalValue).formatted(.currency(code: CurrencyCode.gbp)))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            Text(netAmount, format: .currency(code: CurrencyCode.gbp))
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(.green)
                .monospacedDigit()
        }
        .padding(.vertical, 12)
    }
}

private struct PortfolioTaxYearSummary {
    let taxYear: String
    var grossDividendsGBP: Decimal = .zero
    var withholdingTaxGBP: Decimal = .zero
    var estimatedDividendTaxGBP: Decimal = .zero
    var realisedGainLossGBP: Decimal = .zero
    var estimatedCapitalGainsTaxGBP: Decimal = .zero

    var totalEstimatedTaxGBP: Decimal {
        estimatedDividendTaxGBP + estimatedCapitalGainsTaxGBP
    }
}

private struct PortfolioTaxYearRow: View {

    let summary: PortfolioTaxYearSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary.taxYear)
                .font(.headline)

            taxRow("Gross dividend income", amount: summary.grossDividendsGBP)

            taxRow("Dividend withholding", amount: summary.withholdingTaxGBP)

            taxRow("Estimated dividend tax", amount: summary.estimatedDividendTaxGBP)

            Divider()

            HStack {
                Text("Realised gains / losses")
                    .foregroundColor(.secondary)
                Spacer()
                Text(summary.realisedGainLossGBP, format: .currency(code: CurrencyCode.gbp))
                    .fontWeight(.medium)
                    .foregroundColor(summary.realisedGainLossGBP < .zero ? .red : .primary)
                    .monospacedDigit()
            }
            .font(.subheadline)

            taxRow("Estimated capital gains tax", amount: summary.estimatedCapitalGainsTaxGBP)

            Divider()

            HStack {
                Text("Total estimated tax")
                    .fontWeight(.semibold)
                Spacer()
                Text(summary.totalEstimatedTaxGBP, format: .currency(code: CurrencyCode.gbp))
                    .font(.headline)
                    .fontWeight(.bold)
                    .monospacedDigit()
            }
        }
        .padding(14)
    }

    private func taxRow(_ title: String, amount: Decimal) -> some View {
        HStack {
            Text(title)
                .foregroundColor(.secondary)
            Spacer()
            Text(amount, format: .currency(code: CurrencyCode.gbp))
                .monospacedDigit()
        }
        .font(.subheadline)
    }
}

private struct InformationRow: View {

    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
        }
        .font(.subheadline)
    }
}


@MainActor
private struct PortfolioEditView: View {

    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var portfolio: Portfolio
    let canEditStartDate: Bool

    @State private var name: String
    @State private var notes: String
    @State private var startDate: Date
    @State private var showingError = false
    @State private var errorMessage = ""

    init(portfolio: Portfolio, canEditStartDate: Bool) {
        self.portfolio = portfolio
        self.canEditStartDate = canEditStartDate
        _name = State(initialValue: portfolio.name ?? "")
        _notes = State(initialValue: portfolio.notes ?? "")
        _startDate = State(initialValue: portfolio.startDate ?? portfolio.createdAt ?? Date())
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                TextField("Portfolio name", text: $name)
                    .textInputAutocapitalization(.words)
                TextField("Notes (optional)", text: $notes, axis: .vertical)
                    .lineLimit(2...5)
            } header: {
                Text("Portfolio details")
            }

            Section {
                DatePicker("Simulation start date", selection: $startDate, displayedComponents: .date)
                    .disabled(!canEditStartDate)
                if !canEditStartDate {
                    Label("The start date is locked because this portfolio already has completed trades.", systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Simulation period")
            }

            Section {
                LabeledContent("Starting capital", value: (portfolio.startingCapitalGBP ?? .zero).decimalValue.formatted(.currency(code: portfolio.baseCurrencyCode ?? CurrencyCode.gbp)))
                LabeledContent("Base currency", value: portfolio.baseCurrencyCode ?? CurrencyCode.gbp)
            } header: {
                Text("Financial settings")
            } footer: {
                Text("Starting capital and base currency cannot be changed here. This protects the portfolio's financial history.")
            }
        }
        .navigationTitle("Edit Portfolio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveChanges() }
                    .disabled(trimmedName.isEmpty)
            }
        }
        .alert("Unable to save changes", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
    }

    private func saveChanges() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        portfolio.name = trimmedName
        portfolio.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if canEditStartDate {
            portfolio.startDate = UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
        }
        do {
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}
