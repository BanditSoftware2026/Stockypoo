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

    private var sections: [MarketIndexSection<MarketIndex>] {
        MarketIndexSectionBuilder.sections(
            for: Array(indices),
            market: { $0.market },
            name: { $0.name ?? $0.symbol ?? "" }
        )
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

            let shownSections = sections
            ForEach(shownSections) { section in
                Section {
                    ForEach(section.items, id: \.objectID) { index in
                        indexRow(index)
                    }
                } header: {
                    Text(section.title)
                } footer: {
                    if section.id == shownSections.last?.id {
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
