import SwiftUI
import CoreData

@MainActor
struct MarketIndexCatalogueView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)],
        predicate: NSPredicate(format: "isActive == YES"),
        animation: .default
    ) private var indices: FetchedResults<MarketIndex>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)],
        predicate: NSPredicate(format: "isArchived == NO"),
        animation: .default
    ) private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioID: NSManagedObjectID?
    @State private var errorMessage: String?

    init(portfolio: Portfolio? = nil) {
        _selectedPortfolioID = State(initialValue: portfolio?.objectID)
    }

    private var selectedPortfolio: Portfolio? {
        portfolios.first { $0.objectID == selectedPortfolioID }
    }

    private struct IndexGroup: Identifiable {
        let title: String
        let indices: [MarketIndex]

        var id: String { title }
    }

    private var groupedIndices: [IndexGroup] {
        let grouped = Dictionary(grouping: Array(indices)) { index -> String in
            let market = index.market ?? "Other"
            if market == "Germany" || market == "Eurozone" {
                return "Europe Indices"
            }
            if market == "Commodities · Precious Metals"
                || market == "Commodities · Industrial Metals" {
                return "Commodities — Metals"
            }
            if market.hasPrefix("Commodities · ") {
                return market.replacingOccurrences(of: "Commodities · ", with: "Commodities — ")
            }
            return "\(market) Indices"
        }

        return grouped.keys.sorted { lhs, rhs in
            let lhsIsCommodity = lhs.hasPrefix("Commodities — ")
            let rhsIsCommodity = rhs.hasPrefix("Commodities — ")
            if lhsIsCommodity != rhsIsCommodity { return !lhsIsCommodity }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }.map { title in
            IndexGroup(
                title: title,
                indices: (grouped[title] ?? []).sorted {
                    ($0.name ?? $0.symbol ?? "").localizedCaseInsensitiveCompare(
                        $1.name ?? $1.symbol ?? ""
                    ) == .orderedAscending
                }
            )
        }
    }

    var body: some View {
        List {
            Section {
                if portfolios.isEmpty {
                    Text("Create a portfolio before adding benchmarks.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Portfolio", selection: $selectedPortfolioID) {
                        ForEach(portfolios, id: \.objectID) { portfolio in
                            Text(portfolio.name ?? "Portfolio")
                                .tag(Optional(portfolio.objectID))
                        }
                    }
                }
            } header: {
                Text("Benchmark Portfolio")
            }

            ForEach(groupedIndices) { group in
                Section {
                    ForEach(group.indices, id: \.objectID) { index in
                        indexRow(index)
                    }
                } header: {
                    Text(group.title)
                } footer: {
                    if group.title == groupedIndices.last?.title {
                        Text("Benchmarks are reference data only. They do not create holdings, spend cash, incur fees or affect tax.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Market Indices")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
        .alert("Market Indices", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .onAppear {
            if selectedPortfolioID == nil {
                selectedPortfolioID = portfolios.first?.objectID
            }
            guard DataActivityCoordinator.shared.beginActivity() else {
                errorMessage = DataActivityCoordinator.clearingMessage
                return
            }
            do {
                try MarketIndexCatalogueSeeder.seedIfNeeded(in: context)
            } catch {
                errorMessage = error.localizedDescription
            }
            DataActivityCoordinator.shared.endActivity()
        }
    }

    @ViewBuilder
    private func indexRow(_ index: MarketIndex) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(index.name ?? "Market Index")
                    .font(.headline)
                Text("\(index.symbol ?? "") · \(index.market ?? "") · \(index.currencyCode ?? "") · \(index.providerReturnType.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let portfolio = selectedPortfolio {
                if let benchmark = benchmark(for: index, in: portfolio) {
                    Button(role: .destructive) {
                        guard DataActivityCoordinator.shared.beginActivity() else {
                            errorMessage = DataActivityCoordinator.clearingMessage
                            return
                        }
                        context.delete(benchmark)
                        save()
                        DataActivityCoordinator.shared.endActivity()
                    } label: {
                        Label("Added", systemImage: "checkmark.circle.fill")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Remove \(index.name ?? "index") benchmark")
                    .help("Remove this index from the portfolio benchmarks")
                } else {
                    Button {
                        guard DataActivityCoordinator.shared.beginActivity() else {
                            errorMessage = DataActivityCoordinator.clearingMessage
                            return
                        }
                        _ = PortfolioBenchmark(
                            context: context,
                            portfolio: portfolio,
                            marketIndex: index
                        )
                        save()
                        DataActivityCoordinator.shared.endActivity()
                    } label: {
                        Label("Add", systemImage: "plus.circle")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Add \(index.name ?? "index") benchmark")
                    .help("Add this index as a portfolio benchmark")
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func benchmark(for index: MarketIndex, in portfolio: Portfolio) -> PortfolioBenchmark? {
        let request: NSFetchRequest<PortfolioBenchmark> = PortfolioBenchmark.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND marketIndex == %@",
            portfolio,
            index
        )
        return try? context.fetch(request).first
    }

    private func save() {
        do {
            try context.save()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
