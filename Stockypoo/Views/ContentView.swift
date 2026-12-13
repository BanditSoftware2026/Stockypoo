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
        }
        .navigationViewStyle(.stack)
        .onAppear(perform: recordDailySnapshots)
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
        portfolios.filter { !$0.isArchived }
    }

    private var archivedPortfolios: [Portfolio] {
        portfolios.filter { $0.isArchived }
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
                    }
                } header: {
                    Text("Archived")
                } footer: {
                    Text("Archived portfolios are kept for reference and can be restored at any time.")
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}

private struct PortfolioRow: View {

    let portfolio: Portfolio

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
                    Text("Available cash")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Text(
                        portfolio.availableCashGBP,
                        format: .currency(code: currencyCode)
                    )
                    .font(.title3)
                    .fontWeight(.semibold)
                    .monospacedDigit()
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
