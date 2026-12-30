import SwiftUI
import Charts
import CoreData

private struct DividendForecastInvestmentGroup: Identifiable {
    let date: Date
    let items: [DividendForecastItem]
    var id: Date { date }
}

private struct DividendForecastMonthlyKey: Hashable {
    let date: Date
    let portfolioName: String
    let status: DividendForecastStatus
}

private struct DividendForecastMonth: Identifiable {
    let date: Date
    let portfolioName: String
    let status: DividendForecastStatus
    let amountGBP: Decimal

    var id: String {
        "\(date.timeIntervalSince1970)-\(portfolioName)-\(status.rawValue)"
    }
}

@MainActor
struct DividendForecastView: View {
    @Environment(\.managedObjectContext) private var context

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)]
    )
    private var portfolios: FetchedResults<Portfolio>

    @State private var selectedPortfolioID = "all"
    @State private var forecastItems: [DividendForecastItem] = []
    @State private var forecastError: String?
    @State private var lastUpdated: Date?
    @State private var isRefreshing = false

    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        return value
    }

    private var activePortfolios: [Portfolio] {
        portfolios.filter { !$0.isArchived }
    }

    private var selectedItems: [DividendForecastItem] {
        guard selectedPortfolioID != "all" else { return forecastItems }
        return forecastItems.filter {
            $0.portfolioID.uuidString == selectedPortfolioID
        }
    }

    private var totalForecast: Decimal {
        selectedItems.reduce(.zero) { $0 + $1.grossAmountGBP }
    }

    private var announcedTotal: Decimal {
        selectedItems.filter { $0.status == .announced }
            .reduce(.zero) { $0 + $1.grossAmountGBP }
    }

    private var estimatedTotal: Decimal {
        selectedItems.filter { $0.status == .estimated }
            .reduce(.zero) { $0 + $1.grossAmountGBP }
    }

    private var monthlyBars: [DividendForecastMonth] {
        let grouped = Dictionary(grouping: selectedItems) { item in
            DividendForecastMonthlyKey(
                date: calendar.dateInterval(of: .month, for: item.paymentDate)?.start
                    ?? calendar.startOfDay(for: item.paymentDate),
                portfolioName: item.portfolioName,
                status: item.status
            )
        }

        return grouped.keys.sorted {
            if $0.date != $1.date { return $0.date < $1.date }
            if $0.portfolioName != $1.portfolioName {
                return $0.portfolioName < $1.portfolioName
            }
            return $0.status.rawValue < $1.status.rawValue
        }.map { key in
            DividendForecastMonth(
                date: key.date,
                portfolioName: key.portfolioName,
                status: key.status,
                amountGBP: grouped[key, default: []]
                    .reduce(Decimal.zero) { $0 + $1.grossAmountGBP }
            )
        }
    }

    private var groupedInvestmentItems: [DividendForecastInvestmentGroup] {
        let grouped = Dictionary(grouping: selectedItems) { item in
            calendar.dateInterval(of: .month, for: item.paymentDate)?.start
                ?? calendar.startOfDay(for: item.paymentDate)
        }
        return grouped.keys.sorted().map { date in
            DividendForecastInvestmentGroup(
                date: date,
                items: grouped[date, default: []].sorted {
                    if $0.portfolioName != $1.portfolioName {
                        return $0.portfolioName < $1.portfolioName
                    }
                    return $0.symbol < $1.symbol
                }
            )
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Portfolio", selection: $selectedPortfolioID) {
                    Text("All Portfolios").tag("all")
                    ForEach(activePortfolios, id: \.objectID) { portfolio in
                        Text(portfolio.name ?? "Untitled Portfolio")
                            .tag(portfolio.id?.uuidString ?? "")
                    }
                }
            }

            Section {
                forecastMetric("Total forecast", amount: totalForecast, prominent: true)
                forecastMetric("Announced", amount: announcedTotal, color: .green)
                forecastMetric("Estimated", amount: estimatedTotal, color: .blue)
            } header: {
                Text("Next 12 months")
            } footer: {
                Text("Gross dividend income in GBP. Estimates use historical payments and are not guaranteed.")
            }

            Section {
                if monthlyBars.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.bar")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No forecast dividends")
                            .font(.headline)
                        Text("No announced or sufficiently regular dividend payments were found for this period.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                } else {
                    Chart(monthlyBars) { item in
                        BarMark(
                            x: .value("Month", item.date, unit: .month),
                            y: .value("Dividend", NSDecimalNumber(decimal: item.amountGBP).doubleValue)
                        )
                        .foregroundStyle(by: .value("Forecast type", item.status.rawValue))
                        .position(by: .value("Portfolio", item.portfolioName))
                    }
                    .chartForegroundStyleScale([
                        DividendForecastStatus.announced.rawValue: Color.green,
                        DividendForecastStatus.estimated.rawValue: Color.blue
                    ])
                    .chartLegend(position: .bottom, alignment: .leading)
                    .chartYAxis {
                        AxisMarks(position: .leading)
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .month)) { value in
                            AxisGridLine()
                            AxisValueLabel(format: .dateTime.month(.abbreviated))
                        }
                    }
                    .frame(height: 250)
                }
            } header: {
                Text(selectedPortfolioID == "all" ? "Monthly forecast by portfolio" : "Monthly forecast")
            }

            Section {
                if groupedInvestmentItems.isEmpty {
                    Text("No investment details available.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(groupedInvestmentItems, id: \.date) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(group.date.formatted(.dateTime.month(.wide).year()))
                                    .font(.headline)
                                Spacer()
                                Text(
                                    group.items.reduce(Decimal.zero) { $0 + $1.grossAmountGBP },
                                    format: .currency(code: CurrencyCode.gbp)
                                )
                                .fontWeight(.semibold)
                                .monospacedDigit()
                            }

                            ForEach(group.items) { item in
                                investmentRow(item)
                                if item.id != group.items.last?.id {
                                    Divider()
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                Text("Forecast by investment")
            }

            if let lastUpdated {
                Section {
                    HStack {
                        Text("Last calculated")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(lastUpdated, style: .time)
                            .foregroundStyle(.secondary)
                    }
                    if let forecastError {
                        Text(forecastError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            } else if let forecastError {
                Section {
                    Text(forecastError)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Dividend forecast")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    refreshForecast()
                } label: {
                    if isRefreshing {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
                .accessibilityLabel("Refresh dividend forecast")
                .help("Refresh announced and estimated dividend forecasts")
            }
        }
        .onAppear(perform: refreshForecast)
        .onReceive(
            NotificationCenter.default.publisher(
                for: .NSManagedObjectContextObjectsDidChange,
                object: context
            )
        ) { _ in
            refreshForecast()
        }
    }

    @ViewBuilder
    private func forecastMetric(
        _ title: String,
        amount: Decimal,
        color: Color = .primary,
        prominent: Bool = false
    ) -> some View {
        HStack {
            Text(title)
                .fontWeight(prominent ? .semibold : .regular)
            Spacer()
            Text(amount, format: .currency(code: CurrencyCode.gbp))
                .font(prominent ? .title3 : .body)
                .fontWeight(prominent ? .bold : .semibold)
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }

    private func investmentRow(_ item: DividendForecastItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.symbol)
                        .fontWeight(.semibold)
                    Text(item.companyName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(item.grossAmountGBP, format: .currency(code: CurrencyCode.gbp))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                Text(item.status.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(item.status == .announced ? .green : .blue)
                Text("·")
                    .foregroundStyle(.secondary)
                Text(item.portfolioName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(item.paymentDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Text("\(item.sharesHeld, format: .number) shares")
                Text("\(item.amountPerShare, format: .number.precision(.fractionLength(2...4))) \(item.currencyCode) per share")
                if item.status == .estimated {
                    Text("\(item.frequencyDescription) · avg. \(item.historicalPaymentsUsed)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func refreshForecast() {
        guard !isRefreshing else { return }
        isRefreshing = true
        let currentPortfolios = activePortfolios
        let forecastDate = Date()

        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else { isRefreshing = false; return }
            await ExchangeRatePreparationService().prepareRates(
                for: currentPortfolios,
                asOf: forecastDate,
                in: context
            )

            do {
                forecastItems = try DividendForecastService().forecast(
                    for: currentPortfolios,
                    from: forecastDate,
                    months: 12,
                    in: context
                )
                forecastError = nil
                lastUpdated = Date()
            } catch {
                forecastItems = []
                forecastError = error.localizedDescription
            }

            isRefreshing = false
            DataActivityCoordinator.shared.endActivity()
        }
    }
}
