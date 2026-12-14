import SwiftUI
import CoreData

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
    @State private var showingProviderSettings = false
    @State private var showingTaxSummary = false
    @State private var showingTaxSettings = false
    @State private var portfolioOrder: [UUID] = []
    @State private var portfolioToDelete: Portfolio?
    @State private var showingDeleteConfirmation = false
    @State private var showingDeleteError = false
    @State private var deleteErrorMessage = ""

    private let portfolioOrderKey = "portfolioDisplayOrder"

    var body: some View {
        NavigationView {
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
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingProviderSettings = true
                    } label: {
                        Label("Data", systemImage: "key.horizontal")
                    }
                    .accessibilityHint("Manage market-data provider settings")
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingTaxSummary = true
                    } label: {
                        Label("Tax", systemImage: "percent")
                    }
                    .accessibilityHint("View the combined tax position across all portfolios")
                }
                if activePortfolios.count > 1 || archivedPortfolios.count > 1 {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        EditButton()
                            .accessibilityLabel("Reorder portfolios")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingTaxSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityHint("Edit tax rates, thresholds and Bandit Bank charges")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingCreatePortfolio = true
                    } label: {
                        Label("New Portfolio", systemImage: "plus")
                    }
                    .accessibilityHint("Create a new investment portfolio")
                }
            }
            .sheet(isPresented: $showingStockCatalogue) {
                NavigationView {
                    StockCatalogueView()
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showingCreatePortfolio) {
                NavigationView {
                    NewPortfolioView()
                }
            }
            .sheet(isPresented: $showingProviderSettings) {
                NavigationView {
                    ProviderSettingsView()
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showingTaxSummary) {
                NavigationView {
                    TaxSummaryView()
                }
                .navigationViewStyle(.stack)
            }
            .sheet(isPresented: $showingTaxSettings) {
                NavigationView {
                    TaxSettingsView()
                }
                .navigationViewStyle(.stack)
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            loadPortfolioOrder()
            recordDailySnapshots()
        }
    }

    private func recordDailySnapshots() {
        do {
            _ = try PortfolioPerformanceSnapshotService().recordSnapshots(
                for: Array(portfolios),
                asOf: Date(),
                in: context
            )
            if context.hasChanges {
                try context.save()
            }
        } catch {
            print("ContentView recordDailySnapshots", error)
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

    private var activePortfolios: [Portfolio] {
        let active = portfolios.filter { !$0.isArchived }
        let orderLookup = Dictionary(
            uniqueKeysWithValues: portfolioOrder.enumerated().map { ($1, $0) }
        )
        return active.sorted { first, second in
            let firstID = first.id
            let secondID = second.id

            guard let firstID, let secondID else {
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
        let archived = portfolios.filter { $0.isArchived }
        let orderLookup = Dictionary(
            uniqueKeysWithValues: portfolioOrder.enumerated().map { ($1, $0) }
        )
        return archived.sorted { first, second in
            let firstID = first.id
            let secondID = second.id

            guard let firstID, let secondID else {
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
        .confirmationDialog(
            "Delete \(portfolioToDelete?.name ?? "this portfolio")?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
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

private struct PortfolioRow: View {

    @Environment(\.managedObjectContext) private var context

    let portfolio: Portfolio

    @State private var portfolioValuationGBP: Decimal?

    private var currencyCode: String {
        portfolio.baseCurrencyCode ?? "GBP"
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
                } else if portfolio.isActive {
                    Text("ACTIVE")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .foregroundColor(.green)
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
        do {
            let valuation = try PortfolioMarketValuationService().calculate(
                for: portfolio,
                asOf: Date(),
                in: context
            )

            guard !valuation.hasIncompleteValuation else {
                portfolioValuationGBP = nil
                return
            }

            let cashBalance = (portfolio.cashBalanceGBP ?? .zero).decimalValue
            portfolioValuationGBP = cashBalance + valuation.totalMarketValueGBP
        } catch {
            print("PortfolioRow refreshPortfolioValuation", error)
            portfolioValuationGBP = nil
        }
    }
}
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
        let cleanedAmount = startingCapitalText
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard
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

        let portfolio = Portfolio(
            context: context,
            name: trimmedName,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            startingCapitalGBP: startingCapital,
            startDate: startDate
        )

        do {
            try portfolio.makeActive(in: context)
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
