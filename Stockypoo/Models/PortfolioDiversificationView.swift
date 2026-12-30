import Foundation
import CoreData
import SwiftUI

@MainActor

struct PortfolioDiversificationView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioID: UUID?
    @State private var period: PortfolioCorrelationPeriod = .oneYear
    @State private var report: PortfolioDiversificationReport?
    @State private var selectedCell: PortfolioCorrelationCell?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var refreshRequestID = UUID()
    @State private var refreshTask: Task<Void, Never>?
    @State private var syncTask: Task<Void, Never>?
    @State private var isSyncingBenchmarks = false
    @State private var syncMessage: String?

    private var activePortfolios: [Portfolio] { portfolios.filter { !$0.isArchived && $0.id != nil } }
    private var selectedPortfolios: [Portfolio] {
        activePortfolios.filter { portfolio in
            guard let selectedPortfolioID else { return true }
            return portfolio.id == selectedPortfolioID
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker("Portfolio", selection: $selectedPortfolioID) {
                    Text("All portfolios").tag(nil as UUID?)
                    ForEach(activePortfolios, id: \.objectID) { portfolio in
                        Text(portfolio.name ?? "Untitled portfolio").tag(portfolio.id as UUID?)
                    }
                }
                .pickerStyle(.menu)

                Picker("Period", selection: $period) {
                    ForEach(PortfolioCorrelationPeriod.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if isSyncingBenchmarks {
                    ProgressView("Updating market indices…")
                        .frame(maxWidth: .infinity)
                }
                if let syncMessage {
                    Text(syncMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isLoading {
                    ProgressView("Analysing diversification…")
                        .frame(maxWidth: .infinity)
                }
                if let errorMessage {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Diversification unavailable")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                } else if let report {
                    coverageSection(report)
                    correlationSection(report)
                    benchmarkSection(report)
                    exposureSection(title: "Sector exposure", items: report.sectorExposure,
                        unavailableMessage: "Sector data is not available for these holdings.")
                    exposureSection(title: "Geographical exposure", items: report.countryExposure,
                        unavailableMessage: "Country data is not available for these holdings.",
                        displayName: Self.countryDisplayName)
                } else if !isLoading {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("No diversification data")
                            .font(.headline)
                        Text("Add holdings and import historical market prices to calculate diversification.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                }
            }
            .padding()
        }
        .navigationTitle("Diversification")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: synchroniseAndRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isSyncingBenchmarks)
                .accessibilityLabel("Refresh diversification and market indices")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: period) { _ in refresh() }
        .onChange(of: selectedPortfolioID) { _ in refresh() }
        .onDisappear {
            refreshTask?.cancel()
            refreshTask = nil
            syncTask?.cancel()
            syncTask = nil
        }
        .onChange(of: activePortfolios.compactMap(\.id)) { _ in
            if let selectedPortfolioID,
               !activePortfolios.contains(where: { $0.id == selectedPortfolioID }) {
                self.selectedPortfolioID = nil
            } else { refresh() }
        }
    }

    /// The toolbar refresh: downloads index prices and FX for the benchmarks
    /// of the selected portfolios, then recalculates. Opening the screen or
    /// changing the period only recalculates from stored data.
    private func synchroniseAndRefresh() {
        guard !isSyncingBenchmarks else { return }

        let indices = MarketIndexRefreshService.benchmarkIndices(for: selectedPortfolios)
        guard !indices.isEmpty else {
            syncMessage = nil
            refresh()
            return
        }

        let endDate = Date()
        let startDate = period.startDate(asOf: endDate)
        isSyncingBenchmarks = true
        syncMessage = nil
        syncTask = Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { isSyncingBenchmarks = false; return }
            var message: String?
            var wasCancelled = false
            do {
                let result = try await MarketIndexRefreshService().refresh(
                    indices: indices,
                    from: startDate,
                    through: endDate,
                    in: context
                )
                message = result.failureSummary.map { "Not updated: \($0)" }
            } catch is CancellationError {
                wasCancelled = true
            } catch {
                message = error.localizedDescription
            }
            isSyncingBenchmarks = false
            syncTask = nil
            DataActivityCoordinator.shared.endActivity()
            guard !wasCancelled else { return }
            syncMessage = message
            refresh()
        }
    }

    private func refresh() {
        let requestID = UUID()
        refreshRequestID = requestID
        refreshTask?.cancel()
        refreshTask = nil
        selectedCell = nil
        errorMessage = nil
        let objectIDs = selectedPortfolios.map(\.objectID)
        let coordinator = context.persistentStoreCoordinator
        guard !objectIDs.isEmpty, let coordinator else {
            report = nil
            isLoading = false
            return
        }
        let selectedID = selectedPortfolioID
        let selectedPeriod = period
        isLoading = true
        refreshTask = Task { @MainActor in
            do {
                let result = try await PortfolioDiversificationService().analyseAsync(
                    portfolioObjectIDs: objectIDs, selectedPortfolioID: selectedID,
                    period: selectedPeriod, persistentStoreCoordinator: coordinator
                )
                guard !Task.isCancelled, refreshRequestID == requestID else { return }
                report = result
                isLoading = false
            } catch {
                guard !Task.isCancelled, refreshRequestID == requestID else { return }
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func coverageSection(_ report: PortfolioDiversificationReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Data coverage").font(.headline)
            HStack {
                Label("\(report.pricedHoldingCount) priced", systemImage: "checkmark.circle")
                Spacer()
                Text("\(report.unpricedHoldingCount) unavailable")
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: report.priceCoveragePercentage, total: 100)
            Text("Historical correlation requires at least \(report.minimumObservations) aligned daily returns for each pair. Current price coverage: \(report.priceCoveragePercentage, specifier: "%.0f")%.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let notice = historyNotice(for: report) {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    /// Explains when stored prices start later than the selected period.
    private func historyNotice(for report: PortfolioDiversificationReport) -> String? {
        guard let requestedStart = report.requestedStartDate else { return nil }
        let coverage = PortfolioHistoryCoverage.evaluate(
            requestedStart: requestedStart,
            firstPriceDates: report.holdings.compactMap { $0.prices.keys.min() }
        )
        guard coverage.isTruncated, let latestStart = coverage.latestLateStart else {
            return nil
        }
        let dateStyle = Date.FormatStyle(
            date: .abbreviated,
            time: .omitted,
            timeZone: TimeZone(secondsFromGMT: 0) ?? .current
        )
        let startText = latestStart.formatted(dateStyle)
        let holdings = coverage.lateHoldingCount == coverage.holdingCount
            ? "Stored price history"
            : "Stored price history for \(coverage.lateHoldingCount) of \(coverage.holdingCount) holdings"
        return "\(holdings) starts after the beginning of this period (as late as \(startText)), so these figures cover less than the selected \(report.period.rawValue). Import longer price history to cover the full period."
    }

    private func correlationSection(_ report: PortfolioDiversificationReport) -> some View {
        let holdings = Array(report.holdings.prefix(12))
        var lookup: [String: PortfolioCorrelationCell] = [:]
        for cell in report.correlations {
            lookup[Self.cellKey(cell.firstStockID, cell.secondStockID)] = cell
            lookup[Self.cellKey(cell.secondStockID, cell.firstStockID)] = cell
        }
        let hasPairValue = report.correlations.contains { $0.firstStockID != $0.secondStockID && $0.coefficient != nil }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Correlation heatmap").font(.headline)
            if holdings.isEmpty { Text("No priced holdings are available.").foregroundStyle(.secondary) }
            if holdings.count > 1 && !hasPairValue {
                Text("No pair has \(report.minimumObservations) aligned daily returns in this period. Try a longer period.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            heatmapGrid(holdings: holdings, lookup: lookup)
            if let selectedCell {
                Text("\(selectedCell.firstSymbol) / \(selectedCell.secondSymbol): \(selectedCell.coefficient.map { String(format: "%.3f", $0) } ?? "Insufficient data") · \(selectedCell.observationCount) aligned observations")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("−1 Strong negative"); Spacer(); Text("0"); Spacer(); Text("+1 Strong positive")
            }.font(.caption2).foregroundStyle(.secondary)
            Text("Markets that close at different times, such as the US and the UK, show lower correlations than the underlying assets would.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private static func cellKey(_ first: UUID, _ second: UUID) -> String {
        "\(first.uuidString)|\(second.uuidString)"
    }

    private static let heatmapLabelWidth: CGFloat = 52
    private static let heatmapCellMaxWidth: CGFloat = 64

    private func heatmapGrid(holdings: [PortfolioCorrelationHolding],
                             lookup: [String: PortfolioCorrelationCell]) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Color.clear.frame(width: Self.heatmapLabelWidth, height: 42)
                ForEach(holdings) { holding in
                    Text(holding.symbol).font(.system(size: 9, weight: .semibold))
                        .lineLimit(1).rotationEffect(.degrees(-45))
                        .frame(maxWidth: .infinity).frame(height: 42)
                }
            }
            ForEach(holdings) { row in
                HStack(spacing: 3) {
                    Text(row.symbol).font(.system(size: 9, weight: .semibold))
                        .lineLimit(1).frame(width: Self.heatmapLabelWidth, alignment: .trailing)
                    ForEach(holdings) { column in
                        let cell = lookup[Self.cellKey(row.stockID, column.stockID)]
                        Button { selectedCell = cell } label: {
                            Text(cell?.coefficient.map { String(format: "%.2f", $0) } ?? "—")
                                .font(.system(size: 9, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary).frame(maxWidth: .infinity, minHeight: 30)
                                .background(correlationColour(cell?.coefficient))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain).disabled(cell == nil)
                        .accessibilityLabel("\(row.symbol) and \(column.symbol), \(cell?.coefficient.map { String(format: "%.2f", $0) } ?? "insufficient data"), \(cell?.observationCount ?? 0) observations")
                    }
                }
            }
        }
        // Cap the width so a few holdings do not produce huge cells on iPad,
        // then centre the grid so it sits above the legend's "0" marker.
        .frame(
            maxWidth: Self.heatmapLabelWidth + CGFloat(holdings.count) * Self.heatmapCellMaxWidth
        )
        .frame(maxWidth: .infinity)
    }

    private func benchmarkSection(_ report: PortfolioDiversificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Benchmark correlations").font(.headline)
            if report.benchmarkCorrelations.isEmpty {
                Text("No benchmarks are assigned to the active portfolios. Add an index in the Indices catalogue to enable benchmark comparisons.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.benchmarkCorrelations) { benchmark in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(benchmark.name).font(.subheadline.weight(.semibold))
                        if let reason = benchmark.unavailableReason {
                            Text(reason).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(benchmark.cells.sorted {
                            ($0.coefficient ?? -2) > ($1.coefficient ?? -2)
                        }) { cell in
                            HStack {
                                Text(cell.firstSymbol)
                                Spacer()
                                Text(cell.coefficient.map { String(format: "%.2f", $0) } ?? "—")
                                    .monospacedDigit()
                                Text("\(cell.observationCount) obs")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Text("Benchmark correlations use the selected index return series and GBP-converted prices where exchange-rate history is available. Missing FX or index observations reduce coverage. Markets that close at different times, such as the US and the UK, show lower correlations than the underlying assets would.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func correlationColour(_ value: Double?) -> Color {
        guard let value else { return Color.gray.opacity(0.12) }
        if value < -0.5 { return Color.blue.opacity(0.35) }
        if value < -0.15 { return Color.blue.opacity(0.18) }
        if value > 0.5 { return Color.red.opacity(0.35) }
        if value > 0.15 { return Color.red.opacity(0.18) }
        return Color.gray.opacity(0.12)
    }

    private static func countryDisplayName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    private func exposureSection(title: String, items: [PortfolioExposureItem],
                                 unavailableMessage: String,displayName: @escaping (String) -> String = { $0 }) -> some View {
        let unavailable = items.allSatisfy { $0.name == "Unknown" }
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text("Percentages are based on holdings with an available current valuation.")
                .font(.caption).foregroundStyle(.secondary)
            if items.isEmpty { Text("No exposure data available.").foregroundStyle(.secondary) }
            else if unavailable {
                Text(unavailableMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name == "Unknown" ? item.name : displayName(item.name))
                            Spacer()
                            Text(item.percentage.formatted(.number.precision(.fractionLength(1))) + "%")
                                .monospacedDigit()
                        }
                        ProgressView(value: item.percentage, total: 100)
                    }
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}
