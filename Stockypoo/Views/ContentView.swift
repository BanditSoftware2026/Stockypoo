import SwiftUI
import Charts
import CoreData
import Combine
import OSLog

private let portfolioViewLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
    category: "PortfolioViews"
)

@MainActor
struct ContentView: View {

    @Environment(\.managedObjectContext) private var context

    @FetchRequest(
        sortDescriptors: [
            NSSortDescriptor(key: "createdAt", ascending: false)
        ],
        animation: .default
    )
    private var portfolios: FetchedResults<Portfolio>

    @State private var showingCreatePortfolio = false
    @State private var showingStockCatalogue = false
    @State private var showingMarketIndexCatalogue = false
    @State private var showingCorporateActions = false
    @State private var showingProviderSettings = false
    @State private var showingTaxSummary = false
    @State private var showingTaxSettings = false
    @State private var portfolioOrder: [UUID] = []
    @State private var portfolioToDelete: Portfolio?
    @State private var showingDeleteConfirmation = false
    @State private var showingDeleteError = false
    @State private var deleteErrorMessage = ""
    @State private var isRecordingDailySnapshots = false

    private let portfolioOrderKey = "portfolioDisplayOrder"
    private let dailySnapshotKey = "ContentView.lastDailySnapshotUTC"

    var body: some View {
        NavigationStack {
            Group {
                if portfolios.isEmpty {
                    emptyState
                } else {
                    portfolioList
                }
            }
            .navigationTitle("Portfolios")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingStockCatalogue = true
                    } label: {
                        Label("Stocks", systemImage: "chart.line.uptrend.xyaxis")
                    .help("Browse and manage investments in the stock catalogue")
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingMarketIndexCatalogue = true
                    } label: {
                        Label("Indices", systemImage: "chart.xyaxis.line")
                    }
                    .accessibilityHint("Manage portfolio market benchmarks")
                    .help("Browse and manage market indices")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingCorporateActions = true
                    } label: {
                        Label("Corporate Actions", systemImage: "calendar.badge.clock")
                    }
                    .accessibilityHint("Sync dividends and stock splits, or enter them manually")
                    .help("Sync and manage dividends, splits and other corporate actions")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingProviderSettings = true
                    } label: {
                        Label("Data", systemImage: "key.horizontal")
                    }
                    .accessibilityHint("Manage market-data provider settings")
                    .help("Configure market-data providers and API keys")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingTaxSummary = true
                    } label: {
                        Label("Tax", systemImage: "percent")
                    }
                    .accessibilityHint("View the combined tax position across all portfolios")
                    .help("View the combined tax summary")
                }
                if activePortfolios.count > 1 || archivedPortfolios.count > 1 {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        EditButton()
                            .accessibilityLabel("Reorder portfolios")
                            .help("Reorder portfolios")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingTaxSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityHint("Edit tax rates, thresholds and Bandit Bank charges")
                    .help("Configure tax rates, allowances and Bandit Bank charges")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingCreatePortfolio = true
                    } label: {
                        Label("New Portfolio", systemImage: "plus")
                    }
                    .accessibilityHint("Create a new investment portfolio")
                    .help("Create a new portfolio")
                }
            }
            .sheet(isPresented: $showingStockCatalogue) {
                NavigationStack {
                    StockCatalogueView()
                }
            }
            .sheet(isPresented: $showingMarketIndexCatalogue) {
                NavigationStack {
                    MarketIndexCatalogueView()
                }
            }
            .sheet(isPresented: $showingCreatePortfolio) {
                NavigationStack {
                    NewPortfolioView()
                }
            }
            .sheet(isPresented: $showingCorporateActions) {
                NavigationStack {
                    CorporateActionsSyncView()
                }
            }
            .sheet(isPresented: $showingProviderSettings) {
                NavigationStack {
                    ProviderSettingsView()
                }
            }
            .sheet(isPresented: $showingTaxSummary) {
                NavigationStack {
                    TaxSummaryView()
                }
            }
            .sheet(isPresented: $showingTaxSettings) {
                NavigationStack {
                    TaxSettingsView()
                }
            }
        }
        .onAppear {
            loadPortfolioOrder()
            recordDailySnapshotsIfNeeded()
        }
    }

    private func recordDailySnapshotsIfNeeded() {
        let snapshotDate = Date()
        let dayNumber = Int(
            UTCDateBoundary.startOfDay(for: snapshotDate).timeIntervalSince1970 / 86_400
        )
        guard UserDefaults.standard.integer(forKey: dailySnapshotKey) != dayNumber,
              !isRecordingDailySnapshots else {
            return
        }

        let currentPortfolios = activePortfolios
        isRecordingDailySnapshots = true
        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { isRecordingDailySnapshots = false; return }
            await ExchangeRatePreparationService().prepareRates(
                for: currentPortfolios,
                asOf: snapshotDate,
                in: context
            )

            do {
                _ = try PortfolioPerformanceSnapshotService().recordSnapshots(
                    for: currentPortfolios,
                    asOf: snapshotDate,
                    in: context
                )
                if context.hasChanges {
                    try context.save()
                }
                UserDefaults.standard.set(dayNumber, forKey: dailySnapshotKey)
            } catch {
                portfolioViewLogger.error("Recording daily snapshots failed: \(error.localizedDescription, privacy: .public)")
            }

            isRecordingDailySnapshots = false
            DataActivityCoordinator.shared.endActivity()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 54))
                .foregroundColor(.accentColor)

            Text("Your portfolios")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Create your first portfolio and give it some starting capital. You can then use it to simulate buying and selling investments.")
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                showingCreatePortfolio = true
            } label: {
                Label("Create Portfolio", systemImage: "plus")
                    .font(.headline)
                    .frame(maxWidth: 280)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sortedPortfolios(_ values: [Portfolio]) -> [Portfolio] {
        let orderLookup = Dictionary(
            portfolioOrder.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return values.sorted { first, second in
            guard let firstID = first.id, let secondID = second.id else {
                return (first.createdAt ?? .distantPast) > (second.createdAt ?? .distantPast)
            }

            let firstOrder = orderLookup[firstID] ?? Int.max
            let secondOrder = orderLookup[secondID] ?? Int.max
            if firstOrder != secondOrder {
                return firstOrder < secondOrder
            }
            return (first.createdAt ?? .distantPast) > (second.createdAt ?? .distantPast)
        }
    }

    private var activePortfolios: [Portfolio] {
        sortedPortfolios(portfolios.filter { !$0.isArchived })
    }

    private func loadPortfolioOrder() {
        let savedIDs = UserDefaults.standard.stringArray(forKey: portfolioOrderKey) ?? []
        portfolioOrder = savedIDs.compactMap(UUID.init(uuidString:))
        synchronisePortfolioOrder()
    }

    private func synchronisePortfolioOrder() {
        let existingIDs = portfolios.compactMap(\.id)
        let retainedIDs = portfolioOrder.filter { existingIDs.contains($0) }
        let newIDs = existingIDs.filter { !retainedIDs.contains($0) }
        portfolioOrder = retainedIDs + newIDs
        UserDefaults.standard.set(
            portfolioOrder.map(\.uuidString),
            forKey: portfolioOrderKey
        )
    }

    private func movePortfolios(from source: IndexSet, to destination: Int) {
        var reordered = activePortfolios
        reordered.move(fromOffsets: source, toOffset: destination)

        let activeIDs = reordered.compactMap(\.id)
        let archivedIDs = archivedPortfolios.compactMap(\.id)
        portfolioOrder = activeIDs + archivedIDs
        UserDefaults.standard.set(
            portfolioOrder.map(\.uuidString),
            forKey: portfolioOrderKey
        )
    }

    private var archivedPortfolios: [Portfolio] {
        sortedPortfolios(portfolios.filter { $0.isArchived })
    }

    private func moveArchivedPortfolios(from source: IndexSet, to destination: Int) {
        var reordered = archivedPortfolios
        reordered.move(fromOffsets: source, toOffset: destination)

        let activeIDs = activePortfolios.compactMap(\.id)
        let archivedIDs = reordered.compactMap(\.id)
        portfolioOrder = activeIDs + archivedIDs
        UserDefaults.standard.set(
            portfolioOrder.map(\.uuidString),
            forKey: portfolioOrderKey
        )
    }

    private var portfolioList: some View {
        List {
            NavigationLink(destination: PortfolioPerformanceView()) {
                Label("Portfolio performance", systemImage: "chart.xyaxis.line")
                    .font(.headline)
            }

            NavigationLink(destination: DividendIncomeView()) {
                Label("Dividend income", systemImage: "sterlingsign.circle")
                    .font(.headline)
            }

            NavigationLink(destination: DividendForecastView()) {
                Label("Dividend forecast", systemImage: "chart.bar.xaxis")
                    .font(.headline)
            }

            NavigationLink(destination: PortfolioRiskDashboardView()) {
                Label("Portfolio risk", systemImage: "waveform.path.ecg")
                    .font(.headline)
            }

            NavigationLink(destination: PortfolioDiversificationView()) {
                Label("Diversification", systemImage: "square.grid.3x3")
                    .font(.headline)
            }

            if !activePortfolios.isEmpty {
                Section("Active portfolios") {
                    ForEach(activePortfolios, id: \.objectID) { portfolio in
                        NavigationLink(
                            destination: PortfolioDetailView(portfolio: portfolio)
                        ) {
                            PortfolioRow(portfolio: portfolio)
                        }
                    }
                    .onMove(perform: movePortfolios)
                }
            }

            if !archivedPortfolios.isEmpty {
                Section {
                    ForEach(archivedPortfolios, id: \.objectID) { portfolio in
                        NavigationLink(
                            destination: PortfolioDetailView(portfolio: portfolio)
                        ) {
                            PortfolioRow(portfolio: portfolio)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                portfolioToDelete = portfolio
                                showingDeleteConfirmation = true
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                    .onMove(perform: moveArchivedPortfolios)
                } header: {
                    Text("Archived")
                } footer: {
                    Text("Archived portfolios are kept for reference and can be restored at any time.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .alert(
            "Delete \(portfolioToDelete?.name ?? "this portfolio")?",
            isPresented: $showingDeleteConfirmation
        ) {
            Button("Delete Portfolio", role: .destructive) {
                deleteArchivedPortfolio()
            }
            Button("Cancel", role: .cancel) {
                portfolioToDelete = nil
            }
        } message: {
            Text("This permanently deletes the portfolio and its holdings, transactions, dividends, tax records and performance history. This cannot be undone.")
        }
        .alert("Unable to delete portfolio", isPresented: $showingDeleteError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(deleteErrorMessage)
        }
    }

    private func deleteArchivedPortfolio() {
        guard let portfolio = portfolioToDelete, portfolio.isArchived else { return }

        guard DataActivityCoordinator.shared.beginActivity() else {
            deleteErrorMessage = DataActivityCoordinator.clearingMessage
            showingDeleteError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        let deletedID = portfolio.id
        context.delete(portfolio)

        do {
            try context.save()
            if let deletedID {
                portfolioOrder.removeAll { $0 == deletedID }
                UserDefaults.standard.set(
                    portfolioOrder.map(\.uuidString),
                    forKey: portfolioOrderKey
                )
            }
            portfolioToDelete = nil
        } catch {
            context.rollback()
            portfolioToDelete = nil
            deleteErrorMessage = error.localizedDescription
            showingDeleteError = true
        }
    }
}

@MainActor
private struct PortfolioRow: View {

    @Environment(\.managedObjectContext) private var context

    let portfolio: Portfolio

    @State private var portfolioValuationGBP: Decimal?
    @State private var valuationMessage: String?

    private var currencyCode: String {
        portfolio.baseCurrencyCode ?? CurrencyCode.gbp
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(portfolio.name ?? "Untitled Portfolio")
                    .font(.headline)

                Spacer()

                if portfolio.isArchived {
                    Text("ARCHIVED")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(.secondary)
                }
            }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Portfolio valuation")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    if let portfolioValuationGBP {
                        Text(
                            portfolioValuationGBP,
                            format: .currency(code: currencyCode)
                        )
                        .font(.title3)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                    } else {
                        Text("Unavailable")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Text("Starting capital")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text(
                        (portfolio.startingCapitalGBP ?? .zero).decimalValue,
                        format: .currency(code: currencyCode)
                    )
                    .font(.subheadline)
                    .monospacedDigit()
                }
            }

            if let valuationMessage {
                Text(valuationMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 5) {
                Image(systemName: "calendar")
                    .foregroundColor(.secondary)
                Text("Started")
                    .foregroundColor(.secondary)
                Text(
                    (portfolio.startDate ?? portfolio.createdAt ?? Date())
                        .formatted(date: .abbreviated, time: .omitted)
                )
                .foregroundColor(.secondary)
            }
            .font(.caption)

            if let notes = portfolio.notes, !notes.isEmpty {
                Text(notes)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .onAppear(perform: refreshPortfolioValuation)
        .onReceive(
            NotificationCenter.default.publisher(
                for: .NSManagedObjectContextObjectsDidChange,
                object: context
            )
        ) { notification in
            let changedObjects = (
                notification.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> ?? []
            )
            .union(notification.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? [])
            .union(notification.userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject> ?? [])

            let portfolioChanged = changedObjects.contains { object in
                if let holding = object as? Holding {
                    return holding.portfolio?.objectID == portfolio.objectID
                }
                if let transaction = object as? TradeTransaction {
                    return transaction.portfolio?.objectID == portfolio.objectID
                }
                if let changedPortfolio = object as? Portfolio {
                    return changedPortfolio.objectID == portfolio.objectID
                }
                return false
            }

            guard portfolioChanged else { return }
            DispatchQueue.main.async {
                refreshPortfolioValuation()
            }
        }
    }

    private func refreshPortfolioValuation() {
        let valuationDate = Date()

        Task { @MainActor in
            // A reset may have deleted this portfolio before the task started.
            guard portfolio.managedObjectContext != nil else { return }
            guard DataActivityCoordinator.shared.beginActivity() else { return }
            defer { DataActivityCoordinator.shared.endActivity() }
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

                guard !valuation.hasIncompleteValuation else {
                    let missingPrices = valuation.missingPriceCount
                    let missingRates = valuation.missingExchangeRateCount
                    let skipped = valuation.skippedHoldingCount
                    var issues: [String] = []
                    if missingPrices > 0 {
                        issues.append("\(missingPrices) missing price\(missingPrices == 1 ? "" : "s")")
                    }
                    if missingRates > 0 {
                        issues.append("\(missingRates) missing exchange rate\(missingRates == 1 ? "" : "s")")
                    }
                    if skipped > 0 {
                        issues.append("\(skipped) unvalued holding\(skipped == 1 ? "" : "s")")
                    }
                    valuationMessage = "Incomplete valuation: " + issues.joined(separator: ", ") +
                        ". The last calculated value is retained where available."
                    DataActivityCoordinator.shared.endActivity()
                    return
                }

                let cashBalance = (portfolio.cashBalanceGBP ?? .zero).decimalValue
                portfolioValuationGBP = cashBalance + valuation.totalMarketValueGBP
                valuationMessage = valuation.staleHoldingCount > 0
                    ? "Includes closing prices older than seven days for \(valuation.staleHoldingCount) holding\(valuation.staleHoldingCount == 1 ? "" : "s")."
                    : nil
            } catch {
                portfolioViewLogger.error("Refreshing portfolio valuation failed: \(error.localizedDescription, privacy: .public)")
                valuationMessage = "Unable to recalculate the valuation. The last calculated value is retained where available."
            }
            DataActivityCoordinator.shared.endActivity()
        }
    }
}
@MainActor
private struct NewPortfolioView: View {

    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var notes = ""
    @State private var startingCapitalText = "100000"
    @State private var startDate = Date()
    @State private var showingAlert = false
    @State private var alertMessage = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                TextField("Portfolio name", text: $name)
                    .textInputAutocapitalization(.words)

                TextField("Notes (optional)", text: $notes, axis: .vertical)
                    .lineLimit(2...4)
            } header: {
                Text("Portfolio details")
            }

            Section {
                HStack {
                    Text("£")
                        .foregroundColor(.secondary)

                    TextField("Starting capital", text: $startingCapitalText)
                        .keyboardType(.decimalPad)
                }

                Text("Your portfolio will start with this amount of simulated cash. No real money is involved.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } header: {
                Text("Starting capital")
            }

            Section {
                DatePicker(
                    "Portfolio start date",
                    selection: $startDate,
                    displayedComponents: .date
                )
            } header: {
                Text("Simulation period")
            }

            Section {
                HStack {
                    Text("Base currency")
                    Spacer()
                    Text("GBP (£)")
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("New Portfolio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("Create") {
                    createPortfolio()
                }
                .disabled(trimmedName.isEmpty)
            }
        }
        .alert("Unable to create portfolio", isPresented: $showingAlert) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
    }

    private func createPortfolio() {
        let enteredAmount = startingCapitalText
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasValidNumberFormat = enteredAmount.range(
            of: #"^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]{1,2})?$"#,
            options: .regularExpression
        ) != nil
        let cleanedAmount = enteredAmount.replacingOccurrences(of: ",", with: "")

        // Validate the complete input, including correctly grouped thousands,
        // before Decimal parses it. This rejects valid numeric prefixes such as "12abc".
        guard
            hasValidNumberFormat,
            let startingCapital = Decimal(
                string: cleanedAmount,
                locale: Locale(identifier: "en_GB")
            ),
            startingCapital > .zero
        else {
            alertMessage = "Enter a valid starting amount greater than zero."
            showingAlert = true
            return
        }

        guard DataActivityCoordinator.shared.beginActivity() else {
            alertMessage = DataActivityCoordinator.clearingMessage
            showingAlert = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        Portfolio(
            context: context,
            name: trimmedName,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            startingCapitalGBP: startingCapital,
            startDate: UTCDateBoundary.localCalendarDayAsUTC(for: startDate)
        )

        do {
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            alertMessage = error.localizedDescription
            showingAlert = true
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environment(
                \.managedObjectContext,
                PersistenceController.shared.container.viewContext
            )
    }
}


private enum PortfolioPerformancePeriod: String, CaseIterable, Identifiable {
    case month
    case threeMonths
    case sixMonths
    case year
    case threeYears
    case fiveYears
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .month: return "1M"
        case .threeMonths: return "3M"
        case .sixMonths: return "6M"
        case .year: return "1Y"
        case .threeYears: return "3Y"
        case .fiveYears: return "5Y"
        case .all: return "All"
        }
    }

    func startDate(relativeTo date: Date) -> Date {
        let calendar = Calendar.current
        switch self {
        case .month: return calendar.date(byAdding: .month, value: -1, to: date) ?? date
        case .threeMonths: return calendar.date(byAdding: .month, value: -3, to: date) ?? date
        case .sixMonths: return calendar.date(byAdding: .month, value: -6, to: date) ?? date
        case .year: return calendar.date(byAdding: .year, value: -1, to: date) ?? date
        case .threeYears: return calendar.date(byAdding: .year, value: -3, to: date) ?? date
        case .fiveYears: return calendar.date(byAdding: .year, value: -5, to: date) ?? date
        case .all: return .distantPast
        }
    }
}

private enum PortfolioPerformanceMetric: String, CaseIterable, Identifiable {
    case value
    case returns

    var id: String { rawValue }

    var title: String {
        switch self {
        case .value: return "Value"
        case .returns: return "Return"
        }
    }
}

private struct PortfolioPerformanceChartPoint: Identifiable {
    let date: Date
    let value: Double

    var id: Date { date }
}

@MainActor
private struct PortfolioPerformanceView: View {

    @Environment(\.managedObjectContext) private var context

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    )
    private var portfolios: FetchedResults<Portfolio>

    @FetchRequest
    private var snapshots: FetchedResults<PortfolioPerformanceSnapshot>

    @State private var selectedPortfolioKey = "all"
    @State private var selectedPeriod: PortfolioPerformancePeriod = .year
    @State private var selectedMetric: PortfolioPerformanceMetric = .value
    @State private var showingHistoryGenerator = false
    @State private var isBackfillingPerformanceHistory = false
    @State private var aggregatePointsCache: [PortfolioPerformancePoint] = []
    @State private var benchmarkSeriesCache: [MarketIndexGBPChartSeries] = []
    @State private var isSyncingBenchmarks = false
    @State private var benchmarkSyncMessage: String?

    init() {
        let request: NSFetchRequest<PortfolioPerformanceSnapshot> = PortfolioPerformanceSnapshot.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "snapshotDate", ascending: true)]
        request.predicate = NSPredicate(format: "portfolio.isArchived == NO")
        request.fetchBatchSize = 250
        request.relationshipKeyPathsForPrefetching = ["portfolio"]
        _snapshots = FetchRequest(fetchRequest: request, animation: .none)
    }

    private var selectedPortfolios: [Portfolio] {
        guard selectedPortfolioKey != "all",
              let id = UUID(uuidString: selectedPortfolioKey) else {
            return portfolios.filter { !$0.isArchived }
        }

        return portfolios.filter { !$0.isArchived && $0.id == id }
    }

    private var aggregatePoints: [PortfolioPerformancePoint] {
        aggregatePointsCache
    }

    private var selectedBenchmarkPortfolio: Portfolio? {
        guard selectedPortfolioKey != "all", selectedPortfolios.count == 1 else {
            return nil
        }
        return selectedPortfolios.first
    }

    private var selectedBenchmarkIndices: [MarketIndex] {
        guard let portfolio = selectedBenchmarkPortfolio else { return [] }
        let links = portfolio.benchmarks?.allObjects as? [PortfolioBenchmark] ?? []
        return links.compactMap(\.marketIndex).sorted {
            ($0.name ?? "") < ($1.name ?? "")
        }
    }

    private func refreshAggregatePoints() {
        aggregatePointsCache = PortfolioPerformanceAggregation().points(
            for: selectedPortfolios,
            snapshots: Array(snapshots)
        )
        refreshBenchmarkSeries()
    }

    private func refreshBenchmarkSeries() {
        guard let firstDate = baselinePoint?.date,
              let lastDate = currentPoint?.date else {
            benchmarkSeriesCache = []
            return
        }

        benchmarkSeriesCache = selectedBenchmarkIndices.compactMap { index in
            let bars = index.priceBars?.allObjects as? [IndexPriceBar] ?? []
            return MarketIndexGBPChartSeries.build(
                name: index.name ?? index.symbol ?? "Market Index",
                currencyCode: index.currencyCode ?? CurrencyCode.gbp,
                bars: bars,
                returnType: index.providerReturnType,
                from: firstDate,
                through: lastDate,
                in: context
            )
        }
    }

    private func synchroniseBenchmarks() {
        guard let portfolio = selectedBenchmarkPortfolio else {
            benchmarkSyncMessage = "Choose one portfolio to synchronise its benchmarks."
            return
        }

        let indices = selectedBenchmarkIndices
        guard !indices.isEmpty else {
            benchmarkSyncMessage = "Add at least one benchmark index to this portfolio first."
            return
        }

        isSyncingBenchmarks = true
        benchmarkSyncMessage = nil

        Task {
            await performBenchmarkSynchronisation(
                portfolio: portfolio,
                indices: indices
            )
        }
    }

    @MainActor
    private func performBenchmarkSynchronisation(
        portfolio: Portfolio,
        indices: [MarketIndex]
    ) async {
        defer { isSyncingBenchmarks = false }
        guard DataActivityCoordinator.shared.beginActivity() else { return }
        defer { DataActivityCoordinator.shared.endActivity() }

        do {
            let syncResult = try await MarketIndexRefreshService().refresh(
                indices: indices,
                from: benchmarkStartDate(for: portfolio),
                through: Date(),
                in: context
            )

            refreshBenchmarkSeries()
            var message = "Updated \(syncResult.importedCount) daily index observations from London Strategic Edge. Each benchmark is labelled as price return or total return."
            if let failureSummary = syncResult.failureSummary {
                message += " Not updated: \(failureSummary)"
            }
            benchmarkSyncMessage = message
        } catch {
            benchmarkSyncMessage = error.localizedDescription
        }
    }

    private func benchmarkStartDate(for portfolio: Portfolio) -> Date {
        if let baselineDate = baselinePoint?.date {
            return baselineDate
        }

        if let portfolioStartDate = portfolio.startDate {
            return portfolioStartDate
        }

        if let createdAt = portfolio.createdAt {
            return createdAt
        }

        return selectedPeriod.startDate(relativeTo: Date())
    }

    private func benchmarkFXRequests(
        for indices: [MarketIndex],
        from startDate: Date,
        through endDate: Date
    ) -> Set<HistoricalExchangeRateRequest> {
        var requests = Set<HistoricalExchangeRateRequest>()

        for index in indices {
            let currency = MarketDataCurrencyCode.normalized(index.currencyCode ?? CurrencyCode.gbp)
            guard currency != CurrencyCode.gbp else { continue }

            let bars = index.priceBars?.allObjects as? [IndexPriceBar] ?? []
            for bar in bars {
                guard bar.returnType == index.providerReturnType,
                      let date = bar.tradingDate,
                      date >= startDate,
                      date <= endDate else {
                    continue
                }

                requests.insert(
                    HistoricalExchangeRateRequest(
                        currencyCode: currency,
                        date: date
                    )
                )
            }
        }

        return requests
    }

    private var periodStartDate: Date {
        selectedPeriod.startDate(relativeTo: Date())
    }

    private var baselinePoint: PortfolioPerformancePoint? {
        let points = aggregatePoints
        guard selectedPeriod != .all else {
            return points.first
        }

        // If the portfolio has less history than the selected period,
        // show the available history instead of hiding the chart.
        return points.last { $0.date <= periodStartDate } ?? points.first
    }

    private var chartPoints: [PortfolioPerformancePoint] {
        guard let baselinePoint else { return [] }
        return aggregatePoints.filter { $0.date >= baselinePoint.date && $0.date <= Date() }
    }

    private var currentPoint: PortfolioPerformancePoint? {
        chartPoints.last
    }

    /// Prepare chart values once per view update. Do not run portfolio
    /// aggregation from inside Swift Charts' per-mark builder: that closure
    /// is evaluated repeatedly and was recalculating the full history for
    /// every plotted point, making the metric picker appear frozen.
    private var plottedChartPoints: [PortfolioPerformanceChartPoint] {
        let points = chartPoints
        guard let baselinePoint else { return [] }

        let portfolios = selectedPortfolios
        let aggregation = PortfolioPerformanceAggregation()

        return points.map { point in
            let value: Double
            if selectedMetric == .value {
                value = NSDecimalNumber(decimal: point.valueGBP).doubleValue
            } else if point.date == baselinePoint.date {
                value = 0
            } else {
                let percentage = aggregation.adjustedReturn(
                    from: baselinePoint,
                    to: point,
                    for: portfolios
                )?.percentage ?? .zero
                value = NSDecimalNumber(decimal: percentage).doubleValue
            }

            return PortfolioPerformanceChartPoint(date: point.date, value: value)
        }
    }

    private var adjustedPeriodReturn: PortfolioPerformanceReturn? {
        guard let baselinePoint, let currentPoint, chartPoints.count >= 2 else {
            return nil
        }

        return PortfolioPerformanceAggregation().adjustedReturn(
            from: baselinePoint,
            to: currentPoint,
            for: selectedPortfolios
        )
    }

    private var periodChangeGBP: Decimal? {
        adjustedPeriodReturn?.amountGBP
    }

    private var periodReturnPercentage: Decimal? {
        adjustedPeriodReturn?.percentage
    }

    private var chartSubtitle: String {
        guard let baselinePoint, let currentPoint else {
            return "A complete starting valuation is needed for this period."
        }

        return "\(baselinePoint.date.formatted(date: .abbreviated, time: .omitted)) – \(currentPoint.date.formatted(date: .abbreviated, time: .omitted))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                selectionSection
                summarySection
                chartSection
                benchmarkReportingSection
                explanationSection
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
.task {
            refreshAggregatePoints()
            await backfillPerformanceHistory()
            refreshAggregatePoints()
        }
        .onChange(of: selectedPortfolioKey) { _ in
            refreshAggregatePoints()
            benchmarkSyncMessage = nil
        }
        .onChange(of: selectedPeriod) { _ in
            refreshBenchmarkSeries()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .NSManagedObjectContextObjectsDidChange,
                object: context
            )
            .filter { notification in
                let changedObjects = (
                    notification.userInfo?[NSInsertedObjectsKey] as? Set<NSManagedObject> ?? []
                )
                .union(notification.userInfo?[NSUpdatedObjectsKey] as? Set<NSManagedObject> ?? [])
                .union(notification.userInfo?[NSDeletedObjectsKey] as? Set<NSManagedObject> ?? [])
                return changedObjects.contains {
                    $0 is PortfolioPerformanceSnapshot
                        || $0 is Portfolio
                        || $0 is PortfolioBenchmark
                        || $0 is MarketIndex
                        || $0 is IndexPriceBar
                }
            }
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
        ) { _ in
            refreshAggregatePoints()
        }
        .navigationTitle("Performance")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            #if DEBUG
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingHistoryGenerator = true
                } label: {
                    Image(systemName: "wrench.and.screwdriver")
                }
                .accessibilityLabel("Generate test performance history")
                .help("Generate synthetic performance history for testing")
            }
            #endif
        }
        .sheet(isPresented: $showingHistoryGenerator) {
            NavigationStack {
                PerformanceHistoryGeneratorView()
            }
        }
    }

    @MainActor
    private func backfillPerformanceHistory() async {
        guard !isBackfillingPerformanceHistory else { return }

        // Don't write snapshots while the CGT cash migration is still
        // rewriting them from another context.
        await PersistenceController.shared.waitForTaxCashMigration()
        guard DataActivityCoordinator.shared.beginActivity() else { return }
        defer { DataActivityCoordinator.shared.endActivity() }

        let portfolioIDs = Array(Set(
            portfolios
                .filter { !$0.isArchived }
                .compactMap(\.id)
        ))
        guard !portfolioIDs.isEmpty else { return }

        // Only run the repair once per portfolio and code version. Capture
        // identifiers on the view context; never pass managed objects across queues.
        // Remove legacy per-day keys created by the previous implementation.
        for id in portfolioIDs {
            let legacyPrefix = "performanceHistory.rebuilt.v4.\(id.uuidString)."
            for key in UserDefaults.standard.dictionaryRepresentation().keys
                where key.hasPrefix(legacyPrefix) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        let keysByID = Dictionary(
            uniqueKeysWithValues: portfolioIDs.map {
                ($0, "performanceHistory.rebuilt.v5.\($0.uuidString)")
            }
        )
        let idsNeedingRepair = portfolioIDs.filter { id in
            guard let key = keysByID[id] else { return false }
            return !UserDefaults.standard.bool(forKey: key)
        }
        guard !idsNeedingRepair.isEmpty,
              let coordinator = context.persistentStoreCoordinator else {
            return
        }

        isBackfillingPerformanceHistory = true
        defer { isBackfillingPerformanceHistory = false }

        let backgroundContext = NSManagedObjectContext(
            concurrencyType: .privateQueueConcurrencyType
        )
        backgroundContext.persistentStoreCoordinator = coordinator
        backgroundContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        do {
            try await backgroundContext.perform {
                do {
                    let request: NSFetchRequest<Portfolio> = Portfolio.fetchRequest()
                    request.predicate = NSPredicate(format: "id IN %@", idsNeedingRepair)
                    let backgroundPortfolios = try backgroundContext.fetch(request)

                    let service = PortfolioPerformanceSnapshotService()
                    let cashHistory = PortfolioCashHistoryService()
                    let valuationDate = Date()

                    for portfolio in backgroundPortfolios {
                        _ = try service.backfillMissingSnapshots(
                            for: portfolio,
                            asOf: valuationDate,
                            using: cashHistory,
                            in: backgroundContext
                        )
                    }

                    if backgroundContext.hasChanges {
                        try backgroundContext.save()
                    }
                } catch {
                    backgroundContext.rollback()
                    throw error
                }
            }

            for id in idsNeedingRepair {
                guard let key = keysByID[id] else { continue }
                UserDefaults.standard.set(true, forKey: key)
            }
        } catch {
            portfolioViewLogger.error("Backfilling performance history failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private var selectionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Portfolio")
                .font(.headline)

            Picker("Portfolio", selection: $selectedPortfolioKey) {
                Text("All Portfolios").tag("all")
                ForEach(portfolios.filter { !$0.isArchived }, id: \.objectID) { portfolio in
                    Text(portfolio.name ?? "Untitled Portfolio")
                        .tag(portfolio.id?.uuidString ?? "")
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("Period")
                .font(.headline)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PortfolioPerformancePeriod.allCases) { period in
                        Button {
                            selectedPeriod = period
                        } label: {
                            Text(period.title)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(
                                    selectedPeriod == period
                                        ? Color.accentColor
                                        : Color(.tertiarySystemGroupedBackground)
                                )
                                .foregroundColor(
                                    selectedPeriod == period ? .white : .primary
                                )
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Picker("Display", selection: $selectedMetric) {
                ForEach(PortfolioPerformanceMetric.allCases) { metric in
                    Text(metric.title).tag(metric)
                }
            }
            .pickerStyle(.segmented)

            if let portfolio = selectedBenchmarkPortfolio {
                if selectedBenchmarkIndices.isEmpty {
                    NavigationLink {
                        MarketIndexCatalogueView(portfolio: portfolio)
                    } label: {
                        Label("Add benchmark indices", systemImage: "plus.circle")
                    }
                } else {
                    Button(action: synchroniseBenchmarks) {
                        HStack {
                            if isSyncingBenchmarks {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(isSyncingBenchmarks ? "Updating benchmarks…" : "Refresh benchmark data")
                        }
                    }
                    .disabled(isSyncingBenchmarks)
                }
            } else if selectedPortfolioKey == "all" {
                Text("Select an individual portfolio to include its benchmark indices.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if let benchmarkSyncMessage {
                Text(benchmarkSyncMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var summarySection: some View {
        if let currentPoint {
            VStack(alignment: .leading, spacing: 8) {
                Text(selectedMetric == .value ? "CURRENT PORTFOLIO VALUE" : "RETURN OVER SELECTED PERIOD")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                    .tracking(0.7)

                if selectedMetric == .value {
                    Text(currentPoint.valueGBP, format: .currency(code: CurrencyCode.gbp))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)

                    if let periodChangeGBP, let periodReturnPercentage {
                        Text("\(periodChangeGBP.formatted(.currency(code: CurrencyCode.gbp))) (\(periodReturnPercentage.formatted(.number.precision(.fractionLength(2))))%) over \(selectedPeriod.title)")
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(periodChangeGBP >= .zero ? .green : .red)
                    } else {
                        Text("A second complete valuation is needed to calculate growth.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else if let periodChangeGBP, let periodReturnPercentage {
                    Text("\(periodReturnPercentage.formatted(.number.precision(.fractionLength(2))))%")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                        .foregroundColor(periodChangeGBP >= .zero ? .green : .red)

                    Text("\(periodChangeGBP.formatted(.currency(code: CurrencyCode.gbp))) change · from \(baselinePoint?.valueGBP.formatted(.currency(code: CurrencyCode.gbp)) ?? "—")")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    Text(currentPoint.valueGBP, format: .currency(code: CurrencyCode.gbp))
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    Text("A second complete valuation is needed to calculate return.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Text(chartSubtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            VStack(spacing: 8) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.title)
                    .foregroundColor(.secondary)
                Text("No complete performance valuations")
                    .font(.subheadline.weight(.semibold))
                Text("Historical prices or exchange rates may be missing. Check the market data for this portfolio and try again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(22)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private func formattedPortfolioPerformanceAxisValue(_ value: Double) -> String {
        let magnitude = abs(value)
        let divisor: Double
        let suffix: String

        switch magnitude {
        case 1_000_000_000...:
            divisor = 1_000_000_000
            suffix = "bn"
        case 1_000_000...:
            divisor = 1_000_000
            suffix = "m"
        case 1_000...:
            divisor = 1_000
            suffix = "k"
        default:
            divisor = 1
            suffix = ""
        }

        let scaledValue = magnitude / divisor
        let maximumFractionDigits = scaledValue < 10 && !suffix.isEmpty ? 1 : 0
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = maximumFractionDigits
        formatter.minimumFractionDigits = 0
        formatter.usesGroupingSeparator = true

        let amount = formatter.string(from: NSNumber(value: scaledValue))
            ?? String(format: maximumFractionDigits == 1 ? "%.1f" : "%.0f", scaledValue)
        let sign = value < 0 ? "-£" : "£"
        return "\(sign)\(amount)\(suffix)"
    }

    private var chartSection: some View {
        let plottedPoints = plottedChartPoints
        return VStack(alignment: .leading, spacing: 12) {
            Text(selectedMetric == .value ? "Portfolio value" : "Period return")
                .font(.headline)

            if let baselinePoint, baselinePoint.valueGBP > .zero, !plottedPoints.isEmpty {
                Chart {
                    ForEach(plottedPoints) { point in
                        if selectedMetric == .returns {
                            LineMark(
                                x: .value("Date", point.date),
                                y: .value(selectedMetric.title, point.value)
                            )
                            .foregroundStyle(by: .value("Series", "Portfolio"))
                            .interpolationMethod(.monotone)
                        } else {
                            LineMark(
                                x: .value("Date", point.date),
                                y: .value(selectedMetric.title, point.value)
                            )
                            .interpolationMethod(.monotone)
                        }

                        AreaMark(
                            x: .value("Date", point.date),
                            y: .value(selectedMetric.title, point.value)
                        )
                        .opacity(0.10)
                    }

                    if plottedPoints.count <= 60 {
                        ForEach(plottedPoints) { point in
                            PointMark(
                                x: .value("Date", point.date),
                                y: .value(selectedMetric.title, point.value)
                            )
                            .symbolSize(24)
                        }
                    }

                    if selectedMetric == .returns {
                        ForEach(benchmarkSeriesCache) { series in
                            ForEach(series.points) { point in
                                LineMark(
                                    x: .value("Date", point.date),
                                    y: .value("Period return", point.value)
                                )
                                .foregroundStyle(by: .value("Series", series.name))
                                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3]))
                                .interpolationMethod(.monotone)
                            }
                        }

                        RuleMark(y: .value("Break even", 0))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                }
                .frame(height: 280)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisGridLine()
                        if selectedPeriod == .month {
                            AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                        } else {
                            AxisValueLabel(format: .dateTime.month(.abbreviated).year())
                        }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: selectedMetric == .returns))
                .chartLegend(position: .bottom, alignment: .leading)
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        if selectedMetric == .value,
                           let amount = value.as(Double.self) {
                            AxisValueLabel {
                                Text(formattedPortfolioPerformanceAxisValue(amount))
                            }
                        } else {
                            AxisValueLabel()
                        }
                    }
                }
                .accessibilityLabel(
                    selectedMetric == .value
                        ? "Portfolio value over time"
                        : "Portfolio return over the selected period"
                )
            } else {
                Text("No complete valuations are available for this period.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }


    @ViewBuilder
    private var benchmarkReportingSection: some View {
        if selectedPortfolioKey == "all" {
            EmptyView()
        } else if selectedBenchmarkIndices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Portfolio benchmarks", systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))
                Text("Add the FTSE 100, S&P 500 or NASDAQ Composite to this portfolio to compare its performance.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Benchmark returns")
                    .font(.headline)

                if benchmarkSeriesCache.isEmpty {
                    Text("No comparable benchmark history is available yet. Refresh benchmark data above. USD indices also need historical USD/GBP rates.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(benchmarkSeriesCache) { series in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(series.name)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(series.returnType.title) · GBP")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text("\(series.percentageReturn.formatted(.number.precision(.fractionLength(2))))%")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundColor(series.percentageReturn >= .zero ? .green : .red)
                        }
                    }
                }

                Text("Benchmarks are rebased to the first available index session within the selected portfolio period. Total-return indices include reinvested dividends; where no total-return series is listed, the available price-return series is labelled accordingly. USD index values are converted using historical USD/GBP rates.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    private var explanationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("How performance is calculated", systemImage: "info.circle")
                .font(.subheadline.weight(.semibold))

            Text("Portfolio value includes cash and investments. Return is adjusted for initial capital added after the selected period begins, so new money is not mistaken for investment growth.")

            Text("Return uses the Modified Dietz method: contributions are removed from the gain and weighted by how long they were invested during the selected period. This gives a fairer percentage when a portfolio is added part-way through a period.")

            Text("For All Portfolios, values and external contributions are combined before calculating return. Archived portfolios are excluded. The simulator currently records each portfolio's initial starting capital but does not yet support separate deposits or withdrawals after creation.")

            Text("A portfolio begins at its recorded starting capital on its inception date, so it does not appear as a sudden contribution when its first market valuation arrives. Incomplete refreshes do not replace the last complete valuation.")
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}


#if DEBUG
@MainActor
private struct PerformanceHistoryGeneratorView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    )
    private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioKey = "all"
    @State private var selectedPeriod = "1Y"
    @State private var isWorking = false
    @State private var message: String?
    @State private var showingClearConfirmation = false

    private let generatedIDsKey = "Stockypoo.Debug.GeneratedPerformanceSnapshotIDs"

    private var targetPortfolios: [Portfolio] {
        guard selectedPortfolioKey != "all",
              let id = UUID(uuidString: selectedPortfolioKey) else {
            return portfolios.filter { !$0.isArchived }
        }
        return portfolios.filter { !$0.isArchived && $0.id == id }
    }

    var body: some View {
        Form {
            Section {
                Picker("Portfolio", selection: $selectedPortfolioKey) {
                    Text("All Portfolios").tag("all")
                    ForEach(portfolios.filter { !$0.isArchived }, id: \.objectID) { portfolio in
                        Text(portfolio.name ?? "Untitled Portfolio")
                            .tag(portfolio.id?.uuidString ?? "")
                    }
                }
                Picker("History", selection: $selectedPeriod) {
                    ForEach(["1M", "3M", "6M", "1Y", "3Y", "5Y"], id: \.self) {
                        Text($0).tag($0)
                    }
                }
            } header: {
                Text("Test data")
            } footer: {
                Text("Creates synthetic daily portfolio valuations ending at today's calculated portfolio value. No trades, holdings, cash balances or tax records are changed.")
            }

            Section {
                Button {
                    generateHistory()
                } label: {
                    HStack {
                        Spacer()
                        if isWorking {
                            ProgressView()
                        } else {
                            Label("Generate test history", systemImage: "chart.xyaxis.line")
                        }
                        Spacer()
                    }
                }
                .disabled(isWorking || targetPortfolios.isEmpty)

                Button(role: .destructive) {
                    showingClearConfirmation = true
                } label: {
                    Label("Delete generated test history", systemImage: "trash")
                }
                .disabled(isWorking || generatedSnapshotIDs.isEmpty)
            }

            if let message {
                Section("Result") {
                    Text(message)
                        .font(.footnote)
                }
            }

            Section {
                Text("Generated snapshots are tagged by their IDs in this app's local settings, so the clear action only deletes snapshots created by this tool. Existing performance history is preserved.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Performance Debug")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .alert(
            "Delete generated performance history?",
            isPresented: $showingClearConfirmation
        ) {
            Button("Delete Test History", role: .destructive) {
                clearHistory()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Only snapshots generated by this debug tool will be deleted.")
        }
    }

    private var generatedSnapshotIDs: [String] {
        UserDefaults.standard.stringArray(forKey: generatedIDsKey) ?? []
    }

    private func generateHistory() {
        guard !targetPortfolios.isEmpty else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isWorking = true
        message = nil

        do {
            let calendar = utcCalendar()
            let today = calendar.startOfDay(for: Date())
            let periodOffset: DateComponents
            switch selectedPeriod {
            case "1M": periodOffset = DateComponents(month: -1)
            case "3M": periodOffset = DateComponents(month: -3)
            case "6M": periodOffset = DateComponents(month: -6)
            case "1Y": periodOffset = DateComponents(year: -1)
            case "3Y": periodOffset = DateComponents(year: -3)
            default: periodOffset = DateComponents(year: -5)
            }
            let requestedFirstDay = calendar.date(byAdding: periodOffset, to: today) ?? today
            let service = PortfolioMarketValuationService()
            // Replace previous synthetic data so changing the period or portfolio
            // produces a clean, consistent test series. Genuine snapshots are untouched.
            let previousIDs = generatedSnapshotIDs.compactMap(UUID.init(uuidString:))
            let targetPortfolioIDs = Set(targetPortfolios.map(\.objectID))
            var retainedGeneratedIDs: [String] = []
            if !previousIDs.isEmpty {
                let previousRequest: NSFetchRequest<PortfolioPerformanceSnapshot> = PortfolioPerformanceSnapshot.fetchRequest()
                previousRequest.predicate = NSPredicate(format: "id IN %@", previousIDs)
                let previousSnapshots = try context.fetch(previousRequest)
                for snapshot in previousSnapshots {
                    if let portfolioID = snapshot.portfolio?.objectID,
                       targetPortfolioIDs.contains(portfolioID) {
                        context.delete(snapshot)
                    } else if let id = snapshot.id {
                        retainedGeneratedIDs.append(id.uuidString)
                    }
                }
            }

            var generatedIDs = retainedGeneratedIDs
            var createdCount = 0
            var skippedCount = 0

            for portfolio in targetPortfolios {
                guard portfolio.id != nil else { continue }
                let valuation = try service.calculate(for: portfolio, asOf: Date(), in: context)
                guard !valuation.hasIncompleteValuation else {
                    skippedCount += 1
                    continue
                }

                let cash = (portfolio.cashBalanceGBP ?? .zero).decimalValue
                let currentValue = cash + valuation.totalMarketValueGBP
                guard currentValue > .zero else {
                    skippedCount += 1
                    continue
                }

                // Synthetic history is limited to the portfolio's real inception.
                // Earlier dates are outside its lifetime and aggregation ignores them.
                let inceptionDate: Date
                if let portfolioStartDate = portfolio.startDate {
                    inceptionDate = UTCDateBoundary.localCalendarDayAsUTC(for: portfolioStartDate)
                } else if let createdAt = portfolio.createdAt {
                    inceptionDate = UTCDateBoundary.localCalendarDayAsUTC(for: createdAt)
                } else {
                    inceptionDate = requestedFirstDay
                }
                let startDate = max(requestedFirstDay, inceptionDate)
                guard startDate <= today else {
                    skippedCount += 1
                    continue
                }
                let daySpan = max(1, calendar.dateComponents([.day], from: startDate, to: today).day ?? 1)
                let seed = Double((portfolio.id?.uuidString.unicodeScalars.map { Int($0.value) }.reduce(0, +) ?? 1) % 997) / 997.0
                let targetReturn = -0.15 + seed * 0.50
                let startValue = currentValue / Decimal(1.0 + targetReturn)
                let costBasis = valuation.valuedCostBasisGBP
                let existingRequest: NSFetchRequest<PortfolioPerformanceSnapshot> = PortfolioPerformanceSnapshot.fetchRequest()
                existingRequest.predicate = NSPredicate(format: "portfolio == %@ AND snapshotDate >= %@ AND snapshotDate <= %@", portfolio, startDate as NSDate, today as NSDate)
                let existing = try context.fetch(existingRequest)
                let existingDates = Set(existing.compactMap { $0.snapshotDate })

                for offset in 0...daySpan {
                    guard let date = calendar.date(byAdding: .day, value: offset, to: startDate) else { continue }
                    if existingDates.contains(date) {
                        skippedCount += 1
                        continue
                    }

                    let progress = Double(offset) / Double(daySpan)
                    let trend = pow(1.0 + targetReturn, progress)
                    let phase = seed * Double.pi * 2.0
                    let broadCycle = 0.15 * sin(progress * Double.pi * 6.0 + phase)
                    let shortCycle = 0.065 * sin(progress * Double.pi * 18.0 + phase * 1.7)
                    let dailyMovement = 0.012 * sin(Double(offset) * 1.37 + phase * 2.3)
                    let taper = sin(progress * Double.pi)
                    let factor = trend * max(0.55, 1.0 + (broadCycle + shortCycle + dailyMovement) * taper)
                    let value = offset == daySpan
                        ? currentValue
                        : startValue * Decimal(factor)

                    let snapshot = PortfolioPerformanceSnapshot(context: context)
                    let snapshotID = UUID()
                    snapshot.id = snapshotID
                    snapshot.portfolio = portfolio
                    snapshot.snapshotDate = date
                    snapshot.createdAt = date
                    snapshot.cashBalanceGBP = NSDecimalNumber(decimal: cash * (value / currentValue))
                    snapshot.holdingsMarketValueGBP = NSDecimalNumber(decimal: max(.zero, value - cash * (value / currentValue)))
                    snapshot.holdingsCostBasisGBP = NSDecimalNumber(decimal: costBasis)
                    snapshot.unrealisedGainLossGBP = NSDecimalNumber(decimal: value - cash - costBasis)
                    let startingCapital = (portfolio.startingCapitalGBP ?? .zero).decimalValue
                    snapshot.startingCapitalGBP = NSDecimalNumber(decimal: startingCapital)
                    snapshot.totalPortfolioValueGBP = NSDecimalNumber(decimal: value)
                    snapshot.totalReturnGBP = NSDecimalNumber(decimal: value - startingCapital)
                    snapshot.totalReturnPercentage = startingCapital > .zero
                        ? NSDecimalNumber(decimal: (value - startingCapital) / startingCapital * 100)
                        : nil
                    snapshot.valuedHoldingCount = Int32(valuation.valuedHoldingCount)
                    snapshot.stalePriceCount = 0
                    snapshot.missingPriceCount = 0
                    snapshot.missingExchangeRateCount = 0
                    snapshot.isValuationComplete = true
                    generatedIDs.append(snapshotID.uuidString)
                    createdCount += 1
                }
            }

            try context.save()
            UserDefaults.standard.set(Array(Set(generatedIDs)), forKey: generatedIDsKey)
            message = "Created \(createdCount) daily snapshots. Skipped \(skippedCount) existing dates or portfolios with incomplete valuations."
        } catch {
            context.rollback()
            message = "Unable to generate history: \(error.localizedDescription)"
        }

        isWorking = false
    }

    private func clearHistory() {
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isWorking = true
        let ids = generatedSnapshotIDs.compactMap(UUID.init(uuidString:))
        let request: NSFetchRequest<PortfolioPerformanceSnapshot> = PortfolioPerformanceSnapshot.fetchRequest()
        request.predicate = NSPredicate(format: "id IN %@", ids)
        do {
            let snapshots = try context.fetch(request)
            snapshots.forEach(context.delete)
            try context.save()
            UserDefaults.standard.removeObject(forKey: generatedIDsKey)
            message = "Deleted \(snapshots.count) generated snapshots. Genuine performance history was preserved."
        } catch {
            context.rollback()
            message = "Unable to delete generated history: \(error.localizedDescription)"
        }
        isWorking = false
    }

    private func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}
#endif


private enum DividendIncomePeriod: String, CaseIterable, Identifiable {
    case month = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case year = "1Y"
    case threeYears = "3Y"
    case fiveYears = "5Y"
    case all = "All"

    var id: String { rawValue }

    func startDate(from date: Date, calendar: Calendar) -> Date? {
        switch self {
        case .month: return calendar.date(byAdding: .month, value: -1, to: date)
        case .threeMonths: return calendar.date(byAdding: .month, value: -3, to: date)
        case .sixMonths: return calendar.date(byAdding: .month, value: -6, to: date)
        case .year: return calendar.date(byAdding: .year, value: -1, to: date)
        case .threeYears: return calendar.date(byAdding: .year, value: -3, to: date)
        case .fiveYears: return calendar.date(byAdding: .year, value: -5, to: date)
        case .all: return nil
        }
    }
}

private struct DividendIncomeMonth: Identifiable {
    let date: Date
    let gross: Decimal
    var id: Date { date }
}

private struct DividendIncomeView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "paymentDate", ascending: false)]
    )
    private var dividendRecords: FetchedResults<DividendRecord>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    )
    private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioID = "all"
    @State private var selectedPeriod: DividendIncomePeriod = .year
    @State private var annualBasis = "Tax year"

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        return value
    }

    private var selectedRecords: [DividendRecord] {
        let start = selectedPeriod.startDate(from: Date(), calendar: calendar)
        return dividendRecords.filter { record in
            guard let paymentDate = record.paymentDate else { return false }
            let matchesPortfolio = selectedPortfolioID == "all"
                || record.portfolio?.id?.uuidString == selectedPortfolioID
            let isActivePortfolio = record.portfolio?.isArchived == false
            return isActivePortfolio && matchesPortfolio && (start == nil || paymentDate >= start!)
        }
    }

    private var grossIncome: Decimal {
        selectedRecords.reduce(.zero) {
            $0 + (($1.grossAmountGBP ?? .zero).decimalValue)
        }
    }

    private var withholdingTax: Decimal {
        selectedRecords.reduce(.zero) {
            $0 + (($1.withholdingTaxGBP ?? .zero).decimalValue)
        }
    }

    /// Foreign dividends without a broker-reported deduction.
    private var withholdingEstimates: DividendWithholdingSummary {
        let records = selectedRecords.filter { record in
            record.stock?.countryCode?.uppercased() != "GB"
                && ((record.withholdingTaxGBP ?? .zero).decimalValue == .zero
                    || record.withholdingTaxGBP?.decimalValue
                        == record.withholdingEstimateAmountGBP?.decimalValue)
        }
        return DividendWithholdingSummary(items: records.map {
            DividendWithholdingSummary.Item(
                estimateGBP: $0.withholdingEstimateAmountGBP?.decimalValue,
                paymentDate: $0.paymentDate,
                datasetVersion: $0.withholdingEstimateDatasetVersion
            )
        })
    }

    private var incomeSummaryFooter: String {
        let base = "Amounts are recorded in GBP. Net income is the amount credited to the portfolio after any recorded withholding and estimated dividend tax."
        let estimates = withholdingEstimates
        guard estimates.dividendCount > 0 else { return base }
        return base + " Treaty-rate estimates marked as deducted are included in net income and credited against UK dividend tax; others are for information only. Estimates cover \(estimates.estimatedCount) of \(estimates.dividendCount) foreign dividends in this period."
    }

    private var estimatedTax: Decimal {
        selectedRecords.reduce(.zero) {
            $0 + (($1.estimatedDividendTaxGBP ?? .zero).decimalValue)
        }
    }

    private var netIncome: Decimal {
        selectedRecords.reduce(.zero) {
            $0 + (($1.netAmountGBP ?? .zero).decimalValue)
        }
    }

    private var monthlyIncome: [DividendIncomeMonth] {
        let grouped = Dictionary(grouping: selectedRecords) { record in
            calendar.dateInterval(of: .month, for: record.paymentDate ?? .distantPast)?.start
                ?? calendar.startOfDay(for: record.paymentDate ?? .distantPast)
        }
        return grouped.keys.sorted().map { date in
            let gross = grouped[date, default: []].reduce(Decimal.zero) {
                $0 + (($1.grossAmountGBP ?? .zero).decimalValue)
            }
            return DividendIncomeMonth(date: date, gross: gross)
        }
    }

    private var investmentBreakdown: [(symbol: String, gross: Decimal, count: Int)] {
        let grouped = Dictionary(grouping: selectedRecords) {
            $0.stock?.symbol ?? "Unknown"
        }
        return grouped.map { symbol, records in
            (symbol, records.reduce(Decimal.zero) {
                $0 + (($1.grossAmountGBP ?? .zero).decimalValue)
            }, records.count)
        }
        .sorted { $0.gross > $1.gross }
    }

    private var annualBreakdown: [(label: String, gross: Decimal, net: Decimal)] {
        let grouped = Dictionary(grouping: selectedRecords) { record -> String in
            guard let date = record.paymentDate else { return "Unknown" }
            if annualBasis == "Calendar year" {
                return String(calendar.component(.year, from: date))
            }
            let year = calendar.component(.year, from: date)
            let start = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
            let startYear = date >= start ? year : year - 1
            return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
        }
        return grouped.map { label, records in
            (
                label,
                records.reduce(Decimal.zero) { $0 + (($1.grossAmountGBP ?? .zero).decimalValue) },
                records.reduce(Decimal.zero) { $0 + (($1.netAmountGBP ?? .zero).decimalValue) }
            )
        }
        .sorted { $0.label > $1.label }
    }

    var body: some View {
        List {
            Section {
                Picker("Portfolio", selection: $selectedPortfolioID) {
                    Text("All Portfolios").tag("all")
                    ForEach(portfolios.filter { !$0.isArchived }, id: \.objectID) { portfolio in
                        Text(portfolio.name ?? "Untitled Portfolio")
                            .tag(portfolio.id?.uuidString ?? "")
                    }
                }
                Picker("Period", selection: $selectedPeriod) {
                    ForEach(DividendIncomePeriod.allCases) { period in
                        Text(period.rawValue).tag(period)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                dividendMetric("Gross dividends", amount: grossIncome, prominent: true)
                if withholdingTax > .zero {
                    dividendMetric("Withholding tax", amount: withholdingTax)
                }
                dividendMetric("Estimated dividend tax", amount: estimatedTax)
                dividendMetric("Net income received", amount: netIncome, prominent: true)
                if withholdingEstimates.estimatedCount > 0 {
                    dividendMetric(
                        "Treaty-rate estimate (not deducted)",
                        amount: withholdingEstimates.totalGBP
                    )
                } else if withholdingEstimates.dividendCount > 0 {
                    HStack {
                        Text("Treaty-rate estimate")
                        Spacer()
                        Text("Unavailable")
                            .foregroundColor(.secondary)
                    }
                }
            } header: {
                Text("Income summary")
            } footer: {
                Text(incomeSummaryFooter)
            }

            Section {
                if monthlyIncome.isEmpty {
                    Text("No dividend payments in this period.")
                        .foregroundColor(.secondary)
                } else {
                    Chart(monthlyIncome) { month in
                        BarMark(
                            x: .value("Month", month.date, unit: .month),
                            y: .value("Gross dividends", NSDecimalNumber(decimal: month.gross).doubleValue)
                        )
                        .foregroundStyle(Color.green.gradient)
                    }
                    .frame(height: 220)
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                }
            } header: {
                Text("Monthly dividend income")
            }

            Section {
                if investmentBreakdown.isEmpty {
                    Text("No investment dividend income to show.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(investmentBreakdown, id: \.symbol) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.symbol).fontWeight(.semibold)
                                Text("\(item.count) payment\(item.count == 1 ? "" : "s")")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(item.gross, format: .currency(code: CurrencyCode.gbp))
                                .monospacedDigit()
                        }
                    }
                }
            } header: {
                Text("Income by investment")
            }

            Section {
                Picker("Year basis", selection: $annualBasis) {
                    Text("UK tax year").tag("Tax year")
                    Text("Calendar year").tag("Calendar year")
                }
                ForEach(annualBreakdown, id: \.label) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.label).fontWeight(.semibold)
                        HStack {
                            Text("Gross")
                            Spacer()
                            Text(item.gross, format: .currency(code: CurrencyCode.gbp))
                        }
                        HStack {
                            Text("Net")
                            Spacer()
                            Text(item.net, format: .currency(code: CurrencyCode.gbp))
                        }
                        .foregroundColor(.secondary)
                    }
                    .font(.subheadline)
                }
            } header: {
                Text("Annual breakdown")
            }

            Section {
                if selectedRecords.isEmpty {
                    Text("No dividend payments recorded.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(selectedRecords, id: \.objectID) { record in
                        dividendPaymentRow(record)
                    }
                }
            } header: {
                Text("Payment history")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dividend Income")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func dividendMetric(
        _ title: String,
        amount: Decimal,
        prominent: Bool = false
    ) -> some View {
        HStack {
            Text(title)
                .fontWeight(prominent ? .semibold : .regular)
            Spacer()
            Text(amount, format: .currency(code: CurrencyCode.gbp))
                .fontWeight(prominent ? .semibold : .regular)
                .monospacedDigit()
        }
        .font(prominent ? .body : .subheadline)
    }

    private func dividendPaymentRow(_ record: DividendRecord) -> some View {
        let event = dividendEvent(for: record)
        let isManual = event?.sourceIdentifier == ManualDividendService.sourceIdentifier

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(record.stock?.symbol ?? "Dividend")
                    .fontWeight(.semibold)
                if isManual {
                    Text("MANUAL")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                Spacer()
                Text((record.netAmountGBP ?? .zero).decimalValue, format: .currency(code: CurrencyCode.gbp))
                    .fontWeight(.semibold)
                    .foregroundColor(.green)
                    .monospacedDigit()
            }
            Text(dividendClassification(for: event))
                .font(.caption)
                .foregroundColor(.secondary)
            HStack {
                Text(record.paymentDate?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                Spacer()
                Text("Gross \(((record.grossAmountGBP ?? .zero).decimalValue).formatted(.currency(code: CurrencyCode.gbp)))")
            }
            .font(.caption)
            .foregroundColor(.secondary)
            Text(taxDetail(for: record))
                .font(.caption2)
                .foregroundColor(.secondary)
            if let estimate = withholdingEstimateText(for: record) {
                Text(estimate)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 5)
    }

    private func taxDetail(for record: DividendRecord) -> String {
        let tax = (record.estimatedDividendTaxGBP ?? .zero).decimalValue
        let taxText = "Estimated tax \(tax.formatted(.currency(code: CurrencyCode.gbp)))"
        let withheld = (record.withholdingTaxGBP ?? .zero).decimalValue
        guard withheld > .zero else { return taxText }
        return "Withholding \(withheld.formatted(.currency(code: CurrencyCode.gbp))) · \(taxText)"
    }

    private func withholdingEstimateText(for record: DividendRecord) -> String? {
        DividendWithholdingRowText.estimate(
            countryCode: record.stock?.countryCode,
            actualGBP: (record.withholdingTaxGBP ?? .zero).decimalValue,
            item: DividendWithholdingSummary.Item(
                estimateGBP: record.withholdingEstimateAmountGBP?.decimalValue,
                paymentDate: record.paymentDate,
                datasetVersion: record.withholdingEstimateDatasetVersion
            ),
            rate: record.withholdingEstimateRate?.decimalValue
        )
    }

    private func dividendEvent(for record: DividendRecord) -> MarketDividendEvent? {
        if let eventID = record.dividendEventID {
            let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "id == %@", eventID as NSUUID)
            if let event = try? context.fetch(request).first {
                return event
            }
        }

        // Older payment records may not retain a usable event ID. Fall back
        // to the same stock and payment date rather than losing the label.
        guard let stock = record.stock,
              let paymentDate = record.paymentDate else {
            return nil
        }

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.predicate = NSPredicate(format: "stock == %@", stock)
        guard let events = try? context.fetch(request) else { return nil }

        return events.first {
            DividendPaymentDatePolicy.paymentDate(for: $0) == paymentDate
        }
    }

    private func dividendClassification(for event: MarketDividendEvent?) -> String {
        let explicitType = (event?.value(forKey: "dividendType") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitFrequency = (event?.value(forKey: "frequency") as? NSNumber)?.intValue
        let inferredFrequency = event.flatMap { inferredDividendFrequency(for: $0) }

        let frequency = explicitFrequency ?? inferredFrequency
        let frequencyLabel: String?
        switch frequency {
        case 1: frequencyLabel = "Annual"
        case 2: frequencyLabel = "Semi-annual"
        case 4: frequencyLabel = "Quarterly"
        case 12: frequencyLabel = "Monthly"
        case 52: frequencyLabel = "Weekly"
        case let value? where value > 0:
            frequencyLabel = "\(value) times yearly"
        default:
            frequencyLabel = nil
        }

        // Providers such as Alpha Vantage supply cash dividend events without
        // a type. Only infer "Regular" when several consecutive payment dates
        // establish a consistent cadence.
        let type = explicitType?.isEmpty == false
            ? explicitType
            : (inferredFrequency == nil ? nil : "Regular")

        let parts = [type, frequencyLabel].compactMap { $0 }
        return parts.isEmpty ? "Cash dividend" : parts.joined(separator: " · ")
    }

    private func inferredDividendFrequency(for event: MarketDividendEvent) -> Int? {
        guard let stock = event.stock else { return nil }

        let request: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND eventTypeRawValue ==[c] %@",
            stock,
            "cash"
        )
        guard let events = try? context.fetch(request) else { return nil }

        let dates = Array(Set(events.compactMap {
            DividendPaymentDatePolicy.paymentDate(for: $0) ?? $0.exDate
        })).sorted()
        guard let targetDate = DividendPaymentDatePolicy.paymentDate(for: event) ?? event.exDate,
              let targetIndex = dates.firstIndex(of: targetDate),
              targetIndex >= 2 else {
            return nil
        }

        // Use up to the four intervals immediately preceding this payment.
        let precedingDates = Array(dates[max(0, targetIndex - 4)...targetIndex])
        let gaps = zip(precedingDates, precedingDates.dropFirst()).map {
            $1.timeIntervalSince($0) / 86_400
        }
        guard !gaps.isEmpty else { return nil }

        if gaps.count >= 3, gaps.allSatisfy({ (70...110).contains($0) }) {
            return 4
        }
        if gaps.count >= 2, gaps.allSatisfy({ (150...220).contains($0) }) {
            return 2
        }
        if gaps.count >= 2, gaps.allSatisfy({ (330...400).contains($0) }) {
            return 1
        }
        if gaps.count >= 4, gaps.allSatisfy({ (20...40).contains($0) }) {
            return 12
        }
        return nil
    }
}
