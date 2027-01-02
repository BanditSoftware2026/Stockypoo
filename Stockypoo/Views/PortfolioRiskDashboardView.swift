import SwiftUI
import Charts
import CoreData

struct PortfolioRiskDashboardView: View {

    @Environment(\.managedObjectContext) private var context

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)]
    )
    private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioID: UUID?
    @State private var selectedPeriod: PortfolioRiskPeriod = .oneYear
    @State private var report: PortfolioRiskAnalysisReport?
    @State private var errorMessage: String?
    @State private var isRefreshing = false
    @State private var refreshTask: Task<Void, Never>?
    @State private var refreshRequestID = UUID()

    private var activePortfolios: [Portfolio] {
        portfolios.filter { !$0.isArchived && $0.id != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                selectionControls

                if isRefreshing {
                    ProgressView("Refreshing risk analysis…")
                        .frame(maxWidth: .infinity)
                }

                if let errorMessage {
                    unavailableState(
                        title: "Risk analysis unavailable",
                        message: errorMessage,
                        systemImage: "exclamationmark.triangle"
                    )
                } else if let report {
                    riskOverview(report)
                    drawdownSection(report)
                    betaSection(report)
                    concentrationSection(report)
                    geographicSection(report)
                    dataQualitySection(report)
                } else {
                    unavailableState(
                        title: "No risk data yet",
                        message: "Stockypoo needs complete portfolio valuations and price history before it can calculate risk.",
                        systemImage: "chart.xyaxis.line"
                    )
                }
            }
            .padding()
        }
        .navigationTitle("Portfolio risk")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    refreshAnalysis()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh risk analysis")
            }
        }
        .onAppear(perform: refreshAnalysis)
        .onChange(of: selectedPortfolioID) { _ in refreshAnalysis() }
        .onChange(of: selectedPeriod) { _ in refreshAnalysis() }
        .onChange(of: activePortfolios.compactMap(\.id)) { _ in
            if let selectedPortfolioID,
               !activePortfolios.contains(where: { $0.id == selectedPortfolioID }) {
                self.selectedPortfolioID = nil
            }
            refreshAnalysis()
        }
    }

    private var selectionControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Portfolio", selection: $selectedPortfolioID) {
                Text("All portfolios").tag(nil as UUID?)
                ForEach(activePortfolios, id: \.objectID) { portfolio in
                    Text(portfolio.name ?? "Untitled portfolio")
                        .tag(portfolio.id as UUID?)
                }
            }
            .pickerStyle(.menu)

            Picker("Period", selection: $selectedPeriod) {
                ForEach(PortfolioRiskPeriod.allCases) { period in
                    Text(period.rawValue).tag(period)
                }
            }
            .pickerStyle(.menu)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private func riskOverview(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("Risk overview", subtitle: overviewSubtitle(for: report))

            Label(
                "Returns are not adjusted for external deposits or withdrawals. Cash-flow-adjusted risk requires a dated external cash-flow ledger.",
                systemImage: "info.circle"
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if let metrics = report.metrics {
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    spacing: 12
                ) {
                    RiskMetricCard(
                        title: "Annualised volatility",
                        value: metrics.annualisedVolatilityPercent,
                        suffix: "%",
                        caption: "Based on trading-day returns",
                        systemImage: "waveform.path"
                    )
                    RiskMetricCard(
                        title: "Maximum drawdown",
                        value: metrics.maximumDrawdownPercent,
                        suffix: "%",
                        caption: metrics.maximumDrawdownDate.formatted(date: .abbreviated, time: .omitted),
                        systemImage: "arrow.down.right"
                    )
                    RiskMetricCard(
                        title: "Current drawdown",
                        value: metrics.currentDrawdownPercent,
                        suffix: "%",
                        caption: "From the latest running peak",
                        systemImage: "chart.line.downtrend.xyaxis"
                    )
                    RiskMetricCard(
                        title: "Largest holding",
                        value: report.concentration.largestHoldingPercent,
                        suffix: "%",
                        caption: "Of total portfolio value",
                        systemImage: "chart.pie"
                    )
                }

                Text("\(metrics.observationCount) daily return observations (minimum 20)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            } else {
                unavailableState(
                    title: "Insufficient performance history",
                    message: report.period == .oneMonth
                        ? "\(report.returnObservationCount) of 20 valid adjacent trading-day returns available. A one-month window can fall below this threshold around market holidays or when valuations are missing. Try a longer period for a more reliable sample."
                        : "\(report.returnObservationCount) of 20 valid adjacent trading-day returns available. Check for missing valuations or select a longer period for a more reliable sample.",
                    systemImage: "calendar.badge.exclamationmark"
                )
            }
        }
    }

    private func drawdownSection(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                "Historical drawdown",
                subtitle: "Percentage decline from the previous portfolio peak"
            )

            if let metrics = report.metrics, metrics.drawdownSeries.count > 1 {
                Chart(metrics.drawdownSeries) { point in
                    AreaMark(
                        x: .value("Date", point.date),
                        yStart: .value("Zero", 0),
                        yEnd: .value("Drawdown", point.percentage)
                    )
                    .foregroundStyle(.red.opacity(0.12))

                    LineMark(
                        x: .value("Date", point.date),
                        y: .value("Drawdown", point.percentage)
                    )
                    .foregroundStyle(.red)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }
                .chartYScale(domain: .automatic(includesZero: true))
                .chartYAxisLabel("Drawdown (%)")
                .frame(height: 210)
                .padding(.top, 4)
            } else {
                Text("More complete daily valuations are needed to display drawdown history.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func betaSection(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                "Portfolio beta",
                subtitle: "Current value-weighted provider betas, with cash as zero. Provider benchmarks and periods are not known and may differ between markets, so treat this as an indication."
            )

            if report.beta.portfolios.isEmpty {
                Text("No active portfolios.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                betaRow("All portfolios", result: report.beta.combined)
                Divider()
                ForEach(report.beta.portfolios) { row in
                    betaRow(row.name, result: row.result)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func betaRow(_ name: String, result: PortfolioBeta) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                Text(betaCoverageDescription(result))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if result.unpricedHoldingCount > 0 {
                    Text("Holdings excluded without a valuation: \(result.unpricedHoldingCount)")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            Text(result.beta.map {
                $0.formatted(.number.precision(.fractionLength(2)))
            } ?? "Unavailable")
                .font(.subheadline.monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }

    private func betaCoverageDescription(_ result: PortfolioBeta) -> String {
        guard result.hasPricedHoldings else {
            if result.beta != nil { return "Cash only" }
            return result.unpricedHoldingCount > 0
                ? "No priced holdings"
                : "No holdings or cash"
        }
        guard result.beta != nil else { return "No holding has a provider beta" }
        return "Covers \(formattedPercentage(result.coveragePercent)) of holdings by value"
    }

    private func concentrationSection(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                "Holding concentration",
                subtitle: "Known priced holdings and cash; provider-reported beta indicates market sensitivity, not total risk"
            )

            HStack {
                concentrationSummary(
                    title: "Largest holding",
                    value: report.concentration.largestHoldingPercent
                )
                Spacer()
                concentrationSummary(
                    title: "Top five",
                    value: report.concentration.topFiveHoldingsPercent
                )
            }

            if report.concentration.totalValueGBP <= .zero {
                Text("No priced holdings or cash balances are available.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.concentration.holdings.prefix(10)) { holding in
                    VStack(spacing: 5) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(holding.symbol)
                                    .font(.subheadline.weight(.semibold))
                                Text(holding.companyName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(holding.beta.map {
                                    "Beta \($0.formatted(.number.precision(.fractionLength(2)))) · provider-reported"
                                } ?? "Beta unavailable")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(holding.valueGBP, format: .currency(code: CurrencyCode.gbp))
                                    .font(.subheadline.monospacedDigit())
                                HStack(spacing: 1) {
                                    Text(holding.weightPercent, format: .number.precision(.fractionLength(1)))
                                    Text("%")
                                }
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                        }
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(.tertiarySystemFill))
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: geometry.size.width * min(1, max(0, holding.weightPercent / 100)))
                            }
                        }
                        .frame(height: 6)
                    }
                    .padding(.vertical, 4)
                }

                if report.concentration.cashGBP > .zero {
                    HStack {
                        Label("Cash", systemImage: "banknote")
                        Spacer()
                        Text(report.concentration.cashGBP, format: .currency(code: CurrencyCode.gbp))
                            .monospacedDigit()
                        Text(
                            report.concentration.totalValueGBP > .zero
                                ? formattedPercentage(
                                    NSDecimalNumber(
                                        decimal: report.concentration.cashGBP
                                            / report.concentration.totalValueGBP * 100
                                    ).doubleValue
                                )
                                : "—"
                        )
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 52, alignment: .trailing)
                    }
                    .font(.subheadline)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func geographicSection(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                "Listing country",
                subtitle: "Based on each investment's recorded listing country code; cash excluded"
            )

            if report.concentration.countryAllocations.isEmpty {
                Text("Country exposure is not available for the current holdings.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(report.concentration.countryAllocations) { allocation in
                    HStack {
                        Text(allocation.label)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Text(allocation.valueGBP, format: .currency(code: CurrencyCode.gbp))
                            .font(.subheadline.monospacedDigit())
                        Text(formattedPercentage(allocation.weightPercent))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 54, alignment: .trailing)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func dataQualitySection(_ report: PortfolioRiskAnalysisReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeading("Data quality", subtitle: "Coverage affects how much confidence to place in the results")

            LabeledContent("Portfolios included", value: "\(report.includedPortfolioCount)")
            LabeledContent("Stale-priced holdings", value: "\(report.concentration.stalePriceCount)")
            LabeledContent("Unpriced or incomplete holdings", value: "\(report.concentration.unpricedHoldingCount)")

            if report.concentration.hasIncompleteValuation {
                Label(
                    "Some holdings could not be valued. They are excluded, so the displayed weights may be distorted.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            } else if report.concentration.stalePriceCount > 0 {
                Label(
                    "Some holdings use older closing prices.",
                    systemImage: "clock"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Label(
                    "All current holdings have a usable valuation.",
                    systemImage: "checkmark.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func concentrationSummary(title: String, value: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(value, format: .number.precision(.fractionLength(1)))
                    .font(.title2.weight(.semibold).monospacedDigit())
                Text("%")
                    .font(.title3)
            }
        }
    }

    private func formattedPercentage(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    private func overviewSubtitle(for report: PortfolioRiskAnalysisReport) -> String {
        let scope = report.selectedPortfolioID == nil ? "All active portfolios" : "Selected portfolio"
        return "\(scope) · \(report.period.rawValue)"
    }

    private func unavailableState(
        title: String,
        message: String,
        systemImage: String
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private func refreshAnalysis() {
        errorMessage = nil
        refreshTask?.cancel()
        guard let persistentStoreCoordinator = context.persistentStoreCoordinator else {
            report = nil
            isRefreshing = false
            errorMessage = "Portfolio data is unavailable."
            return
        }

        // Pass object IDs across queues; managed objects stay on their owning context.
        let portfolioObjectIDs = Array(portfolios.map(\.objectID))
        let requestedPortfolioID = selectedPortfolioID
        let requestedPeriod = selectedPeriod
        let requestID = UUID()
        refreshRequestID = requestID
        isRefreshing = true

        refreshTask = Task { @MainActor in
            do {
                let refreshedReport = try await PortfolioRiskAnalysisService().analyseAsync(
                    portfolioObjectIDs: portfolioObjectIDs,
                    selectedPortfolioID: requestedPortfolioID,
                    period: requestedPeriod,
                    persistentStoreCoordinator: persistentStoreCoordinator
                )
                guard !Task.isCancelled, refreshRequestID == requestID else { return }
                report = refreshedReport
                isRefreshing = false
            } catch {
                guard !Task.isCancelled, refreshRequestID == requestID else { return }
                report = nil
                errorMessage = error.localizedDescription
                isRefreshing = false
            }
        }
    }
}

private struct RiskMetricCard: View {
    let title: String
    let value: Double
    let suffix: String
    let caption: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value, format: .number.precision(.fractionLength(1)))
                    .font(.title2.weight(.semibold).monospacedDigit())
                Text(suffix)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(caption)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
