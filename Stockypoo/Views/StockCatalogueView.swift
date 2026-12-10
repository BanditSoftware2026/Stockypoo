import SwiftUI
import CoreData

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
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingWatchlistOnly.toggle()
                } label: {
                    Label(showingWatchlistOnly ? "All Stocks" : "Watchlist",
                          systemImage: showingWatchlistOnly ? "list.bullet" : "star")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAddStock = true
                } label: {
                    Label("Add Investment", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddStock) {
            NavigationView {
                AddStockView()
                    .environment(\.managedObjectContext, context)
            }
            .navigationViewStyle(.stack)
        }
    }

    private var emptyMessage: String {
        if showingWatchlistOnly { return "Star investments to keep them on your watchlist." }
        if !searchText.isEmpty { return "Try a different company name, ticker or exchange." }
        return "Add a share, ETF or fund to begin building your catalogue."
    }
}

private struct StockCatalogueRow: View {
    let stock: Stock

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

    var body: some View {
        Form {
            Section("Investment") {
                LabeledContent("Company", value: stock.companyName ?? "—")
                LabeledContent("Ticker", value: stock.symbol ?? "—")
                LabeledContent("Asset type", value: stock.assetType.rawValue.uppercased())
            }
            Section("Market") {
                LabeledContent("Exchange", value: stock.exchangeCode ?? "—")
                LabeledContent("Country", value: stock.countryCode ?? "—")
                LabeledContent("Trading currency", value: stock.currencyCode ?? "—")
            }
            Section {
                Toggle("Add to watchlist", isOn: watchlistBinding)
            } footer: {
                Text("Watchlist investments are easy to find without adding them to a portfolio.")
            }
        }
        .navigationTitle(stock.symbol ?? "Investment")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unable to update watchlist", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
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

private struct AddStockView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var companyName = ""
    @State private var symbol = ""
    @State private var countryCode = "GB"
    @State private var exchangeCode = "LSE"
    @State private var assetType: AssetType = .stock
    @State private var addToWatchlist = true
    @State private var showingError = false
    @State private var errorMessage = ""

    private let ukExchanges = ["LSE", "AIM"]
    private let usExchanges = ["NYSE", "NASDAQ", "NYSE American"]
    private var exchanges: [String] { countryCode == "GB" ? ukExchanges : usExchanges }
    private var currencyCode: String { countryCode == "GB" ? "GBP" : "USD" }
    private var cleanedName: String { companyName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanedSymbol: String { symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }

    var body: some View {
        Form {
            Section("Investment details") {
                TextField("Company or fund name", text: $companyName)
                    .textInputAutocapitalization(.words)
                TextField("Ticker symbol", text: $symbol)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Picker("Asset type", selection: $assetType) {
                    Text("Share").tag(AssetType.stock)
                    Text("ETF").tag(AssetType.etf)
                    Text("Fund").tag(AssetType.fund)
                }
            }
            Section("Market") {
                Picker("Country", selection: $countryCode) {
                    Text("United Kingdom").tag("GB")
                    Text("United States").tag("US")
                }
                .onChange(of: countryCode) { newValue in
                    exchangeCode = newValue == "GB" ? "LSE" : "NYSE"
                }
                Picker("Exchange", selection: $exchangeCode) {
                    ForEach(exchanges, id: \.self) { exchange in
                        Text(exchange).tag(exchange)
                    }
                }
                LabeledContent("Trading currency", value: currencyCode)
            }
            Section {
                Toggle("Add to watchlist", isOn: $addToWatchlist)
            }
        }
        .navigationTitle("Add Investment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveStock() }
                    .disabled(cleanedName.isEmpty || cleanedSymbol.isEmpty)
            }
        }
        .alert("Unable to add investment", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
    }

    private func saveStock() {
        let request = NSFetchRequest<Stock>(entityName: "Stock")
        request.fetchLimit = 1
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "symbol ==[c] %@", cleanedSymbol),
            NSPredicate(format: "exchangeCode ==[c] %@", exchangeCode)
        ])
        do {
            if try context.count(for: request) > 0 {
                errorMessage = "An investment with this ticker and exchange is already in the catalogue."
                showingError = true
                return
            }
            _ = Stock(
                context: context,
                symbol: cleanedSymbol,
                companyName: cleanedName,
                exchangeCode: exchangeCode,
                countryCode: countryCode,
                currencyCode: currencyCode,
                assetType: assetType,
                isWatchlisted: addToWatchlist
            )
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

struct StockCatalogueView_Previews: PreviewProvider {
    static var previews: some View {
        NavigationView { StockCatalogueView() }
            .environment(\.managedObjectContext,
                         PersistenceController.shared.container.viewContext)
    }
}
