import SwiftUI
import CoreData
import Charts

@MainActor
struct StockCatalogueView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "companyName", ascending: true)],
        predicate: NSPredicate(format: "isActive == YES"),
        animation: .default
    ) private var stocks: FetchedResults<Stock>

    @State private var searchText = ""
    @State private var showingAddStock = false
    @State private var showingWatchlistOnly = false
    @State private var stockPendingRemoval: Stock?
    @State private var showingRemoveConfirmation = false
    @State private var removalError: String?

    private var filteredStocks: [Stock] {
        stocks.filter { stock in
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty
                || (stock.companyName ?? "").localizedCaseInsensitiveContains(query)
                || (stock.symbol ?? "").localizedCaseInsensitiveContains(query)
                || (stock.exchangeCode ?? "").localizedCaseInsensitiveContains(query)
            return matchesSearch && (!showingWatchlistOnly || stock.isWatchlisted)
        }
    }

    var body: some View {
        List {
            if filteredStocks.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: showingWatchlistOnly ? "star" : "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text(showingWatchlistOnly ? "No Watchlist Investments" : "No Investments Found")
                        .font(.headline)
                    Text(emptyMessage)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .listRowBackground(Color.clear)
            } else {
                ForEach(filteredStocks, id: \.objectID) { stock in
                    NavigationLink {
                        StockDetailView(stock: stock)
                    } label: {
                        StockCatalogueRow(stock: stock)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            stockPendingRemoval = stock
                            showingRemoveConfirmation = true
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Stock Catalogue")
        .searchable(text: $searchText, prompt: "Company, ticker or exchange")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") {
                    dismiss()
                }
                .accessibilityHint("Return to portfolios")
                .help("Close the stock catalogue")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingWatchlistOnly.toggle()
                } label: {
                    Label(showingWatchlistOnly ? "All Stocks" : "Watchlist",
                          systemImage: showingWatchlistOnly ? "list.bullet" : "star")
                .help(showingWatchlistOnly ? "Show all catalogue investments" : "Show watchlist investments")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAddStock = true
                } label: {
                    Label("Add Investment", systemImage: "plus")
                    .help("Add an investment to the stock catalogue")
                }
            }
        }
        .sheet(isPresented: $showingAddStock) {
            NavigationStack {
                AddStockView()
                    .environment(\.managedObjectContext, context)
            }
        }
        .alert("Remove investment from catalogue?", isPresented: $showingRemoveConfirmation) {
            Button("Cancel", role: .cancel) {
                stockPendingRemoval = nil
            }
            Button("Remove", role: .destructive) {
                if let stock = stockPendingRemoval {
                    removeFromCatalogue(stock)
                }
                stockPendingRemoval = nil
            }
        } message: {
            Text("The investment will be removed from the catalogue but its historical records will be preserved. Investments currently held in a portfolio cannot be removed.")
        }
        .alert("Unable to remove investment", isPresented: Binding(
            get: { removalError != nil },
            set: { if !$0 { removalError = nil } }
        )) {
            Button("OK", role: .cancel) { removalError = nil }
        } message: {
            Text(removalError ?? "")
        }
    }

    private func removeFromCatalogue(_ stock: Stock) {
        guard DataActivityCoordinator.shared.beginActivity() else {
            removalError = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        let request: NSFetchRequest<Holding> = Holding.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(
            format: "stock == %@ AND quantity > 0",
            stock
        )

        do {
            guard try context.count(for: request) == 0 else {
                removalError = "You cannot remove this investment while it is held in a portfolio. Sell the holding first."
                return
            }

            // Archive rather than physically deleting: trade and dividend
            // history may still refer to this Stock record.
            stock.isActive = false
            stock.isWatchlisted = false
            try context.save()
        } catch {
            context.rollback()
            removalError = error.localizedDescription
        }
    }

    private var emptyMessage: String {
        if showingWatchlistOnly { return "Star investments to keep them on your watchlist." }
        if !searchText.isEmpty { return "Try a different company name, ticker or exchange." }
        return "Add a share, ETF or fund to begin building your catalogue."
    }
}

private func catalogueSymbolName(for assetType: AssetType) -> String {
    switch assetType {
    case .etf: return "chart.pie"
    case .commodity: return "scalemass"
    case .crypto: return "bitcoinsign.circle"
    default: return "building.2"
    }
}

private struct StockCatalogueRow: View {
    @ObservedObject var stock: Stock

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: catalogueSymbolName(for: stock.assetType))
                .font(.title3)
                .foregroundColor(.accentColor)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(stock.companyName ?? "Unknown investment")
                    .font(.headline)
                    .lineLimit(1)
                Text("\(stock.symbol ?? "—") · \(stock.exchangeCode ?? "—")")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            Spacer()
            if stock.isWatchlisted {
                Image(systemName: "star.fill")
                    .foregroundColor(.yellow)
                    .accessibilityLabel("On watchlist")
            }
            Text(stock.currencyCode ?? "")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

private enum StockDetailPage: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case company = "Company"
    case figures = "Figures"
    case activity = "Activity"

    var id: Self { self }
}

@MainActor
private struct StockDetailView: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject var stock: Stock
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var page = StockDetailPage.overview
    @State private var profile = CompanyProfileLoadState.idle
    @State private var isLoadingPrices = false
    @State private var priceLoadError: String?


    @FetchRequest private var priceBars: FetchedResults<DailyPriceBar>
    @FetchRequest private var dividendEvents: FetchedResults<MarketDividendEvent>
    @FetchRequest private var stockSplitEvents: FetchedResults<StockSplitEvent>
    @FetchRequest private var holdings: FetchedResults<Holding>

    init(stock: Stock) {
        self.stock = stock
        let priceRequest: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        priceRequest.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: false)
        ]
        priceRequest.predicate = NSPredicate(format: "stock == %@", stock)
        priceRequest.fetchLimit = 30
        _priceBars = FetchRequest(fetchRequest: priceRequest)

        let dividendRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        dividendRequest.sortDescriptors = [
            NSSortDescriptor(key: "exDate", ascending: false)
        ]
        dividendRequest.predicate = NSPredicate(format: "stock == %@", stock)
        dividendRequest.fetchLimit = 10
        _dividendEvents = FetchRequest(fetchRequest: dividendRequest)

        let splitRequest: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        splitRequest.sortDescriptors = [
            NSSortDescriptor(key: "effectiveDate", ascending: false)
        ]
        splitRequest.predicate = NSPredicate(format: "stock == %@", stock)
        splitRequest.fetchLimit = 10
        _stockSplitEvents = FetchRequest(fetchRequest: splitRequest)

        _holdings = FetchRequest(
            sortDescriptors: [NSSortDescriptor(key: "updatedAt", ascending: false)],
            predicate: NSPredicate(format: "stock == %@ AND quantity > 0", stock)
        )
    }

    private var latestPrice: DailyPriceBar? {
        priceBars.first
    }

    private var latestPriceText: String {
        let amount = latestPrice?.closePrice?.decimalValue ?? Decimal.zero
        let currency = latestPrice?.currencyCode ?? stock.currencyCode ?? CurrencyCode.gbp
        return amount.formattedPrice(currencyCode: currency)
    }

    private var latestPriceDateText: String {
        let date = latestPrice?.tradingDate ?? Date()
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        Form {
            Section {
                Picker("Details page", selection: $page) {
                    ForEach(availablePages) { page in
                        Text(page.rawValue).tag(page)
                    }
                }
                .pickerStyle(.segmented)
            }
            pageContent
        }
        .onChange(of: page) { newPage in
            if newPage == .company || newPage == .figures { loadProfileIfNeeded() }
        }
        .navigationTitle(stock.symbol ?? "Investment")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unable to update watchlist", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
    }

    // Commodities are not companies, so they have no profile pages.
    private var availablePages: [StockDetailPage] {
        [.commodity, .crypto].contains(stock.assetType)
        ? [.overview, .activity]
        : StockDetailPage.allCases
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .overview:
            investmentSection
            marketPriceSection
            priceHistorySection
            watchlistSection
        case .company:
            StockClassificationSection(stock: stock, onManualRefresh: reloadProfile)
            profileContent { CompanyOverviewSections(details: $0) }
        case .figures:
            profileContent { CompanyFigureSections(details: $0) }
        case .activity:
            holdingsSection
            dividendsSection
            stockSplitsSection
        }
    }

    @ViewBuilder
    private func profileContent<Content: View>(
        @ViewBuilder content: (CompanyProfileDetails) -> Content
    ) -> some View {
        switch profile {
        case .idle, .loading:
            Section { ProgressView("Loading company profile…") }
        case .loaded(let details):
            content(details)
        case .notFound:
            Section { Text("London Strategic Edge has no matching company profile.") }
        case .failed(let message):
            Section {
                Text(message)
                Button("Try again", action: loadProfile)
            }
        }
    }

    private func loadProfileIfNeeded() {
        if case .idle = profile { loadProfile() }
    }

    // A load already in flight will bring current data, so don't start another.
    private func reloadProfile() {
        if case .loading = profile { return }
        loadProfile()
    }

    private func loadProfile() {
        profile = .loading
        Task { @MainActor in
            do {
                guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                      !apiKey.isEmpty else {
                    profile = .failed(LondonStrategicEdgeError.invalidAPIKey.localizedDescription)
                    return
                }
                let details = try await LondonStrategicEdgeProvider(apiKey: apiKey)
                    .fetchCompanyProfileDetails(
                        symbol: stock.symbol ?? "",
                        countryCode: stock.countryCode ?? "",
                        companyName: stock.companyName ?? "",
                        marketCode: stock.marketCode
                    )
                profile = details.map(CompanyProfileLoadState.loaded) ?? .notFound
            } catch {
                profile = .failed(error.localizedDescription)
            }
        }
    }

    private var investmentSection: some View {
        Section("Investment") {
            LabeledContent("Company", value: stock.companyName ?? "—")
            LabeledContent("Ticker", value: stock.symbol ?? "—")
            LabeledContent("Asset type", value: stock.assetType.rawValue.uppercased())
            LabeledContent("Exchange", value: stock.exchangeCode ?? "—")
            LabeledContent("Country", value: stock.countryCode ?? "—")
            LabeledContent("Trading currency", value: stock.currencyCode ?? "—")
        }
    }

    private var marketPriceSection: some View {
        Section("Market price") {
            if let price = latestPrice {
                VStack(alignment: .leading, spacing: 6) {
                    Text(latestPriceText)
                        .font(.title2.bold())
                    Text("Closing price · \(latestPriceDateText)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                if let source = price.sourceIdentifier, !source.isEmpty {
                    LabeledContent("Data source", value: source)
                }
                if let fetchedAt = price.fetchedAt {
                    LabeledContent(
                        "Imported",
                        value: fetchedAt.formatted(date: .abbreviated, time: .shortened)
                    )
                }
            } else {
                Label("No market prices imported yet", systemImage: "chart.line.downtrend.xyaxis")
                    .foregroundColor(.secondary)
                Text("Load price history to display the latest available closing price here.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var priceHistorySection: some View {
        Section("Price history") {
            if priceBars.isEmpty {
                Text("No price history has been imported yet.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                priceHistoryChart
                Text("Showing the latest \(priceBars.count) available trading days.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if isLoadingPrices {
                ProgressView("Loading price history…")
            } else {
                Button(
                    priceBars.isEmpty ? "Load price history" : "Refresh price history",
                    action: loadPriceHistory
                )
            }
            if let priceLoadError {
                Text(priceLoadError)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        }
    }

    private func loadPriceHistory() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            priceLoadError = DataActivityCoordinator.clearingMessage
            return
        }
        isLoadingPrices = true
        priceLoadError = nil
        Task { @MainActor in
            do {
                try await StalePriceRefreshService().importHistory(for: stock, in: context)
            } catch {
                priceLoadError = error.localizedDescription
            }
            isLoadingPrices = false
            DataActivityCoordinator.shared.endActivity()
        }
    }

    private var priceHistoryChart: some View {
        Chart(Array(priceBars.reversed()), id: \.objectID) { bar in
            LineMark(
                x: .value("Trading date", bar.tradingDate ?? Date()),
                y: .value("Closing price", (bar.closePrice ?? .zero).doubleValue)
            )
        }
        .frame(height: 190)
        .accessibilityLabel(
            "Closing price history for \(stock.companyName ?? stock.symbol ?? "investment")"
        )
    }

    private var dividendsSection: some View {
        Section("Market dividends") {
            if dividendEvents.isEmpty {
                Text("No market dividend events imported.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(dividendEvents, id: \.objectID) { event in
                    dividendEventRow(event)
                }
            }
        }
    }

    private func dividendEventRow(_ event: MarketDividendEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(dividendAmountText(for: event))
                .font(.body.weight(.medium))
            Text(dividendDateText(for: event))
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func dividendAmountText(for event: MarketDividendEvent) -> String {
        let amount = (event.amountPerShare ?? .zero).decimalValue
        let currency = event.currencyCode ?? stock.currencyCode ?? CurrencyCode.gbp
        return amount.formatted(.currency(code: currency)) + " per share"
    }

    private func dividendDateText(for event: MarketDividendEvent) -> String {
        let date = event.exDate ?? Date()
        return "Ex-dividend date · \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    private var stockSplitsSection: some View {
        Section("Stock splits") {
            if stockSplitEvents.isEmpty {
                Text("No stock split events imported.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(stockSplitEvents, id: \.objectID) { event in
                    stockSplitEventRow(event)
                }
            }
        }
    }

    private func stockSplitEventRow(_ event: StockSplitEvent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(stockSplitRatioText(for: event))
                .font(.body.weight(.medium))
            HStack(spacing: 8) {
                Text(stockSplitDateText(for: event))
                    .font(.caption)
                    .foregroundColor(.secondary)
                if event.sourceIdentifier == ManualStockSplitService.sourceIdentifier {
                    Text("MANUAL")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
            }
        }
    }

    private func stockSplitRatioText(for event: StockSplitEvent) -> String {
        let numerator = event.numerator?.decimalValue ?? .zero
        let denominator = event.denominator?.decimalValue ?? .zero

        return "\(event.actionType.displayName) · \(numerator.formatted()) : \(denominator.formatted())"
    }

    private func stockSplitDateText(for event: StockSplitEvent) -> String {
        let date = event.effectiveDate ?? Date()
        return "Effective date · \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    private var holdingsSection: some View {
        Section("Your portfolios") {
            if holdings.isEmpty {
                Text("This investment is not currently held in any portfolio.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                ForEach(holdings, id: \.objectID) { holding in
                    holdingRow(holding)
                }
            }
        }
    }

    private func holdingRow(_ holding: Holding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(holding.portfolio?.name ?? "Portfolio")
                .font(.body.weight(.medium))
            Text(holdingSummaryText(for: holding))
                .font(.caption)
                .foregroundColor(.secondary)

            if holding.needsOpeningBalanceDateReview {
                Text("Please check this estimated opening date. It was inferred from the holding's last update before Stockypoo tracked opening dates.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            if holding.openingBalanceDate != nil || holding.needsOpeningBalanceDateReview {
                LabeledContent(
                    "Opening date",
                    value: (holding.openingBalanceDate
                            ?? holding.updatedAt
                            ?? Date()).formatted(date: .abbreviated, time: .omitted)
                )
            }
        }
    }

    private func holdingSummaryText(for holding: Holding) -> String {
        let quantity = (holding.quantity ?? .zero).stringValue
        let cost = (holding.totalCostBasisGBP ?? .zero).decimalValue
        let formattedCost = cost.formatted(.currency(code: CurrencyCode.gbp))
        return "\(quantity) shares/units · Cost basis \(formattedCost)"
    }

    private var watchlistSection: some View {
        Section {
            Toggle("Add to watchlist", isOn: watchlistBinding)
        } footer: {
            Text("Watchlist investments are easy to find without adding them to a portfolio.")
        }
    }

    private var watchlistBinding: Binding<Bool> {
        Binding(
            get: { stock.isWatchlisted },
            set: { newValue in
                guard DataActivityCoordinator.shared.beginActivity() else {
                    errorMessage = DataActivityCoordinator.clearingMessage
                    showingError = true
                    return
                }
                stock.isWatchlisted = newValue
                do {
                    try context.save()
                } catch {
                    context.rollback()
                    errorMessage = error.localizedDescription
                    showingError = true
                }
                DataActivityCoordinator.shared.endActivity()
            }
        )
    }
}

private struct StockSearchResult: Identifiable {
    let symbol: String
    let name: String
    let exchangeName: String
    let exchangeCode: String
    let countryCode: String
    let currencyCode: String
    let providerInstrumentID: String
    let assetType: AssetType
    let isActive: Bool
    let market: LondonStrategicEdgeMarket

    var id: String { "\(exchangeCode):\(symbol):\(providerInstrumentID)" }

    init(_ instrument: LondonStrategicEdgeInstrument) {
        symbol = instrument.symbol
        name = instrument.name
        exchangeName = instrument.market.displayName
        exchangeCode = instrument.exchangeCode
        countryCode = instrument.countryCode
        currencyCode = instrument.currencyCode
        providerInstrumentID = instrument.providerInstrumentID
        assetType = instrument.assetType
        isActive = instrument.isActive
        market = instrument.market
    }

}

@MainActor
private struct AddStockView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var results: [StockSearchResult] = []
    @State private var market: LondonStrategicEdgeMarket = .ukStocks
    @State private var addToWatchlist = true
    @State private var isSearching = false
    @State private var errorMessage: String?
    @State private var hasSearched = false

    private var cleanedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                Picker("Market", selection: $market) {
                    ForEach(LondonStrategicEdgeMarket.allCases) { market in
                        Text(market.displayName).tag(market)
                    }
                }
                .pickerStyle(.menu)

                HStack {
                    TextField("Company name or ticker", text: $searchText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit(search)

                    Button("Search", action: search)
                        .disabled(cleanedSearchText.isEmpty || isSearching)
                }

                if isSearching {
                    HStack {
                        ProgressView()
                        Text("Searching \(market.displayName)…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

            } header: {
                Text("Find an investment")
            } footer: {
                Text("Searches London Strategic Edge. UK prices are in pence, US and Canadian prices in dollars, European shares use their quoted currency, and crypto prices use the pair's quote currency.")
            }

            if !results.isEmpty {
                Section("Search results") {
                    ForEach(results) { instrument in
                        Button {
                            save(instrument)
                        } label: {
                            searchResultRow(instrument)
                        }
                        .buttonStyle(.plain)
                         .disabled(!instrument.isActive)
                        .opacity(instrument.isActive ? 1 : 0.45)
                    }
                }
            } else if hasSearched && !cleanedSearchText.isEmpty && !isSearching && errorMessage == nil {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No matching investments found", systemImage: "magnifyingglass")
                            .font(.headline)
                        Text(market == .euStocks
                             ? "London Strategic Edge covers a limited set of European shares, so this company may not be available. Check the spelling or try its ticker symbol."
                             : "\(market.displayName) did not find an instrument matching “\(cleanedSearchText)”. Check the spelling or try its ticker symbol.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Toggle("Add to watchlist", isOn: $addToWatchlist)
            } footer: {
                Text("Watchlist investments are easy to find without adding them to a portfolio.")
            }
        }
        .navigationTitle("Add Investment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .onChange(of: searchText) { _ in
            hasSearched = false
            results = []
        }
        .onChange(of: market) { _ in
            hasSearched = false
            results = []
        }
        .alert("Stockypoo couldn't complete that request", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Please try again.")
        }
    }

    private func searchResultRow(_ instrument: StockSearchResult) -> some View {
        HStack(spacing: 12) {
            Image(systemName: catalogueSymbolName(for: instrument.assetType))
                .font(.title3)
                .foregroundColor(.accentColor)
                .frame(width: 38, height: 38)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 9))

            VStack(alignment: .leading, spacing: 4) {
                Text(instrument.name)
                    .font(.body.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(2)

                Text("\(instrument.symbol) · \(instrument.exchangeName)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                if !instrument.isActive {
                    Text("This instrument is no longer active")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(instrument.currencyCode)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)
                if !instrument.countryCode.isEmpty {
                    Text(instrument.countryCode)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .contentShape(Rectangle())
    }

    private func search() {
        guard !cleanedSearchText.isEmpty, !isSearching else { return }

        isSearching = true
        hasSearched = true
        errorMessage = nil
        results = []

        let searchedMarket = market
        let query = cleanedSearchText

        Task {
            do {
                guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                      !apiKey.isEmpty else {
                    throw AddInvestmentSearchError.missingCredential
                }
                let found = try await LondonStrategicEdgeProvider(apiKey: apiKey)
                    .searchInstruments(matching: query, market: searchedMarket)
                if searchedMarket == market && query == cleanedSearchText {
                    results = found.map(StockSearchResult.init)
                }
            } catch {
                hasSearched = false
                errorMessage = error.localizedDescription
            }

            isSearching = false
        }
    }

    private func save(_ instrument: StockSearchResult) {
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        let request: NSFetchRequest<Stock> = Stock.fetchRequest()
        request.predicate = NSPredicate(format: "symbol ==[c] %@", instrument.symbol)

        do {
            let matchingStocks = try context.fetch(request).filter {
                $0.londonStrategicEdgeMarket == instrument.market
            }

            if matchingStocks.contains(where: \.isActive) {
                errorMessage = "\(instrument.symbol) (\(instrument.market.displayName)) is already in your Stockypoo catalogue."
                return
            }

            let stock: Stock
            if let archivedStock = matchingStocks.first {
                // Reactivate the existing record so historical trades,
                // dividends and other relationships remain attached to it.
                stock = archivedStock
                stock.companyName = instrument.name
                stock.exchangeCode = instrument.exchangeCode
                stock.countryCode = instrument.countryCode
                stock.currencyCode = instrument.currencyCode
                stock.providerInstrumentID = instrument.providerInstrumentID
                stock.assetType = instrument.assetType
                stock.marketCode = instrument.market.rawValue
                stock.isActive = true
                stock.isWatchlisted = addToWatchlist
            } else {
                stock = Stock(
                    context: context,
                    symbol: instrument.symbol,
                    companyName: instrument.name,
                    exchangeCode: instrument.exchangeCode,
                    countryCode: instrument.countryCode,
                    currencyCode: instrument.currencyCode,
                    providerInstrumentID: instrument.providerInstrumentID,
                    assetType: instrument.assetType,
                    isWatchlisted: addToWatchlist,
                    marketCode: instrument.market.rawValue
                )
            }

            try context.save()
            classify(stock)
            importPriceHistory(for: stock)
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }
}


private extension AddStockView {
    /// Best effort: the detail screen offers a retry, which reports any error.
    func importPriceHistory(for stock: Stock) {
        let context = context
        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { return }
            try? await StalePriceRefreshService().importHistory(for: stock, in: context)
            DataActivityCoordinator.shared.endActivity()
        }
    }

    /// Best effort: a failure leaves the stock unclassified, and the detail
    /// screen's refresh reports any error.
    func classify(_ stock: Stock) {
        guard ![.commodity, .crypto].contains(stock.assetType) else { return }
        let context = context
        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { return }
            guard let apiKey = try? MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                  !apiKey.isEmpty else {
                DataActivityCoordinator.shared.endActivity()
                return
            }
            _ = try? await StockClassificationService(context: context)
                .refresh(stock, using: LondonStrategicEdgeProvider(apiKey: apiKey))
            DataActivityCoordinator.shared.endActivity()
        }
    }
}

private enum AddInvestmentSearchError: LocalizedError {
    case missingCredential

    var errorDescription: String? {
        "Save your London Strategic Edge API key in Provider Settings before searching."
    }
}
struct StockCatalogueView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack { StockCatalogueView() }
            .environment(\.managedObjectContext,
                         PersistenceController.shared.container.viewContext)
    }
}
