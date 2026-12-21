import SwiftUI
import CoreData
import Charts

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
        let request = NSFetchRequest<Holding>(entityName: "Holding")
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

private struct StockCatalogueRow: View {
    @ObservedObject var stock: Stock

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: stock.assetType == .etf ? "chart.pie" : "building.2")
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

private struct StockDetailView: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject var stock: Stock
    @State private var showingError = false
    @State private var errorMessage = ""

    @FetchRequest private var priceBars: FetchedResults<DailyPriceBar>
    @FetchRequest private var dividendEvents: FetchedResults<MarketDividendEvent>
    @FetchRequest private var stockSplitEvents: FetchedResults<StockSplitEvent>
    @FetchRequest private var holdings: FetchedResults<Holding>

    init(stock: Stock) {
        self.stock = stock
        let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        priceRequest.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: false)
        ]
        priceRequest.predicate = NSPredicate(format: "stock == %@", stock)
        priceRequest.fetchLimit = 30
        _priceBars = FetchRequest(fetchRequest: priceRequest)

        let dividendRequest = NSFetchRequest<MarketDividendEvent>(entityName: "MarketDividendEvent")
        dividendRequest.sortDescriptors = [
            NSSortDescriptor(key: "exDate", ascending: false)
        ]
        dividendRequest.predicate = NSPredicate(format: "stock == %@", stock)
        dividendRequest.fetchLimit = 10
        _dividendEvents = FetchRequest(fetchRequest: dividendRequest)

        let splitRequest = NSFetchRequest<StockSplitEvent>(entityName: "StockSplitEvent")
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
        let currency = latestPrice?.currencyCode ?? stock.currencyCode ?? "GBP"
        return amount.formatted(.currency(code: currency))
    }

    private var latestPriceDateText: String {
        let date = latestPrice?.tradingDate ?? Date()
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        Form {
            investmentSection
            StockClassificationSection(stock: stock)
            marketPriceSection
            priceHistorySection
            dividendsSection
            stockSplitsSection
            holdingsSection
            watchlistSection
        }
        .navigationTitle(stock.symbol ?? "Investment")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unable to update watchlist", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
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
                Text("Stockypoo will show the latest closing price here when a licensed market-data feed is connected.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var priceHistorySection: some View {
        Section("Price history") {
            if priceBars.isEmpty {
                Text("Historical prices will appear here when market data becomes available.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } else {
                priceHistoryChart
                Text("Showing the latest \(priceBars.count) available trading days.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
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
        let currency = event.currencyCode ?? stock.currencyCode ?? "GBP"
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

        return "Split · \(numerator.formatted()) : \(denominator.formatted())"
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
                DatePicker(
                    "Opening date",
                    selection: Binding(
                        get: {
                            holding.openingBalanceDate
                                ?? holding.updatedAt
                                ?? Date()
                        },
                        set: { newDate in
                            holding.openingBalanceDate = UTCDateBoundary.localCalendarDayAsUTC(for: newDate)
                            holding.needsOpeningBalanceDateReview = false
                            saveHoldingDate()
                        }
                    ),
                    displayedComponents: .date
                )
            }
        }
    }

    private func saveHoldingDate() {
        do {
            try context.save()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    private func holdingSummaryText(for holding: Holding) -> String {
        let quantity = (holding.quantity ?? .zero).stringValue
        let cost = (holding.totalCostBasisGBP ?? .zero).decimalValue
        let formattedCost = cost.formatted(.currency(code: "GBP"))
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
                stock.isWatchlisted = newValue
                do {
                    try context.save()
                } catch {
                    context.rollback()
                    errorMessage = error.localizedDescription
                    showingError = true
                }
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

    var id: String { "\(exchangeCode):\(symbol):\(providerInstrumentID)" }

    init(_ instrument: LondonStrategicEdgeInstrument) {
        symbol = instrument.symbol
        name = instrument.name
        exchangeName = "London Stock Exchange"
        exchangeCode = instrument.exchangeCode
        countryCode = instrument.countryCode
        currencyCode = instrument.currencyCode
        providerInstrumentID = instrument.providerInstrumentID
        assetType = instrument.assetType
        isActive = instrument.isActive
    }

    init(_ instrument: TwelveDataInstrument) {
        symbol = instrument.symbol
        name = instrument.name
        exchangeName = instrument.stockExchange?.displayName ?? instrument.exchange
        exchangeCode = instrument.stockExchange?.rawValue ?? instrument.exchange
        countryCode = instrument.countryCode?.rawValue ?? ""
        currencyCode = instrument.currencyCode
        providerInstrumentID = instrument.providerInstrumentID
        assetType = instrument.assetType
        isActive = instrument.isSupportedByStockypoo
    }
}

private struct AddStockView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var results: [StockSearchResult] = []
    @State private var searchProvider: MarketDataProviderOption = .londonStrategicEdge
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
                Picker("Market-data provider", selection: $searchProvider) {
                    Text("London Strategic Edge").tag(MarketDataProviderOption.londonStrategicEdge)
                    Text("Twelve Data").tag(MarketDataProviderOption.twelveData)
                }
                .pickerStyle(.segmented)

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
                        Text("Searching \(searchProvider.displayName)…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

            } header: {
                Text("Find an investment")
            } footer: {
                Text(searchProvider == .londonStrategicEdge ? "Searches London-listed shares. Prices are quoted in pence." : "Searches the Twelve Data catalogue for supported UK and US instruments.")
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
                        Text("\(searchProvider.displayName) did not find an instrument matching “\(cleanedSearchText)”. Check the spelling or try its ticker symbol.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Toggle("Add to watchlist", isOn: $addToWatchlist)
            } footer: {
                Text("Search results are supplied by the selected provider. Choose London Strategic Edge for London-listed shares or Twelve Data for its supported UK and US catalogue.")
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
        .onChange(of: searchProvider) { _ in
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
            Image(systemName: instrument.assetType == .etf ? "chart.pie" : "building.2")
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
                Text(instrument.countryCode)
                    .font(.caption2)
                    .foregroundColor(.secondary)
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

        Task {
            do {
                switch searchProvider {
                case .londonStrategicEdge:
                    guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                          !apiKey.isEmpty else {
                        throw AddInvestmentSearchError.missingCredential(.londonStrategicEdge)
                    }
                    let provider = LondonStrategicEdgeProvider(apiKey: apiKey)
                    results = try await provider.searchInstruments(matching: cleanedSearchText).map(StockSearchResult.init)
                case .twelveData:
                    guard let apiKey = try MarketDataCredentialStore.credential(for: .twelveData),
                          !apiKey.isEmpty else {
                        throw AddInvestmentSearchError.missingCredential(.twelveData)
                    }
                    let provider = TwelveDataProvider(apiKey: apiKey)
                    results = try await provider.searchInstruments(matching: cleanedSearchText).map(StockSearchResult.init)
                case .alphaVantage:
                    throw AddInvestmentSearchError.unsupportedProvider
                }
                if results.isEmpty {
                    errorMessage = nil
                }
            } catch {
                hasSearched = false
                errorMessage = error.localizedDescription
            }

            isSearching = false
        }
    }

    private func save(_ instrument: StockSearchResult) {
        let request = NSFetchRequest<Stock>(entityName: "Stock")
        request.fetchLimit = 1
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "symbol ==[c] %@", instrument.symbol),
            NSPredicate(format: "exchangeCode ==[c] %@", instrument.exchangeCode)
        ])

        do {
            if try context.count(for: request) > 0 {
                errorMessage = "\(instrument.symbol) on \(instrument.exchangeName) is already in your Stockypoo catalogue."
                return
            }

            let stock = Stock(
                context: context,
                symbol: instrument.symbol,
                companyName: instrument.name,
                exchangeCode: instrument.exchangeCode,
                countryCode: instrument.countryCode,
                currencyCode: instrument.currencyCode,
                providerInstrumentID: instrument.providerInstrumentID,
                assetType: instrument.assetType,
                isWatchlisted: addToWatchlist
            )

            try context.save()
            classify(stock)
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
    }
}


private extension AddStockView {
    /// Best effort: a failure leaves the stock unclassified, and the detail
    /// screen's refresh reports any error.
    func classify(_ stock: Stock) {
        let context = context
        Task { @MainActor in
            guard let apiKey = try? MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                  !apiKey.isEmpty else { return }
            _ = try? await StockClassificationService(context: context)
                .refresh(stock, using: LondonStrategicEdgeProvider(apiKey: apiKey))
        }
    }
}

private enum AddInvestmentSearchError: LocalizedError {
    case missingCredential(MarketDataProviderOption)
    case unsupportedProvider

    var errorDescription: String? {
        switch self {
        case .missingCredential(let provider):
            return "Save your \(provider.displayName) API key in Provider Settings before searching."
        case .unsupportedProvider:
            return "Alpha Vantage does not provide an investment search catalogue."
        }
    }
}

struct StockCatalogueView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationStack { StockCatalogueView() }
            .environment(\.managedObjectContext,
                         PersistenceController.shared.container.viewContext)
    }
}
