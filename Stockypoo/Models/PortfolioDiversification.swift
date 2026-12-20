import Foundation
import CoreData
import SwiftUI

// MARK: - Correlation models

enum PortfolioCorrelationPeriod: String, CaseIterable, Identifiable {
    case oneMonth = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case threeYears = "3Y"
    case fiveYears = "5Y"

    var id: String { rawValue }

    func startDate(asOf date: Date) -> Date {
        let months: Int
        switch self {
        case .oneMonth: months = 1
        case .threeMonths: months = 3
        case .sixMonths: months = 6
        case .oneYear: months = 12
        case .threeYears: months = 36
        case .fiveYears: months = 60
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(
            byAdding: .month,
            value: -months,
            to: UTCDateBoundary.startOfDay(for: date)
        ) ?? date
    }
}

struct PortfolioCorrelationHolding: Identifiable {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let countryCode: String
    let sector: String?
    let marketValueGBP: Decimal
    let prices: [Date: Decimal]

    var id: UUID { stockID }
}

struct PortfolioCorrelationCell: Identifiable {
    let firstStockID: UUID
    let secondStockID: UUID
    let firstSymbol: String
    let secondSymbol: String
    let coefficient: Double?
    let observationCount: Int

    var id: String { "\(firstStockID.uuidString)-\(secondStockID.uuidString)" }
}

struct PortfolioExposureItem: Identifiable {
    let name: String
    let valueGBP: Decimal
    let percentage: Double
    var id: String { name }
}

struct PortfolioBenchmarkCorrelation: Identifiable {
    let marketIndexID: UUID
    let name: String
    let cells: [PortfolioCorrelationCell]
    var id: UUID { marketIndexID }
}

struct PortfolioDiversificationReport {
    let holdings: [PortfolioCorrelationHolding]
    let correlations: [PortfolioCorrelationCell]
    let benchmarkCorrelations: [PortfolioBenchmarkCorrelation]
    let countryExposure: [PortfolioExposureItem]
    let sectorExposure: [PortfolioExposureItem]
    let totalMarketValueGBP: Decimal
    let pricedHoldingCount: Int
    let unpricedHoldingCount: Int
    let priceCoveragePercentage: Double
    let period: PortfolioCorrelationPeriod
    let minimumObservations: Int
}

// MARK: - Correlation calculator

enum PortfolioCorrelationCalculator {
    static let minimumObservations = 20

    static func returns(from prices: [Date: Decimal]) -> [Date: Double] {
        let ordered = prices
            .filter { $0.value > .zero }
            .sorted { $0.key < $1.key }

        guard ordered.count > 1 else { return [:] }

        var result: [Date: Double] = [:]
        for index in 1..<ordered.count {
            let previous = NSDecimalNumber(decimal: ordered[index - 1].value).doubleValue
            let current = NSDecimalNumber(decimal: ordered[index].value).doubleValue
            guard previous.isFinite, current.isFinite, previous > 0 else { continue }
            let change = current / previous - 1
            guard change.isFinite else { continue }
            result[ordered[index].key] = change
        }
        return result
    }

    static func coefficient(
        first: [Date: Double],
        second: [Date: Double],
        minimumObservations: Int = minimumObservations
    ) -> (value: Double?, count: Int) {
        let commonDates = Set(first.keys).intersection(second.keys).sorted()
        let pairs = commonDates.compactMap { date -> (Double, Double)? in
            guard let x = first[date], let y = second[date],
                  x.isFinite, y.isFinite else { return nil }
            return (x, y)
        }

        guard pairs.count >= minimumObservations else {
            return (nil, pairs.count)
        }

        let count = Double(pairs.count)
        let meanX = pairs.reduce(0) { $0 + $1.0 } / count
        let meanY = pairs.reduce(0) { $0 + $1.1 } / count

        // Floating-point averaging can leave tiny residual variance for a
        // mathematically constant series. Treat variation below this relative
        // precision threshold as zero rather than reporting a spurious value.
        let rangeX = (pairs.map(\\.0).max() ?? meanX) - (pairs.map(\\.0).min() ?? meanX)
        let rangeY = (pairs.map(\\.1).max() ?? meanY) - (pairs.map(\\.1).min() ?? meanY)
        let toleranceX = max(1, abs(meanX)) * 1e-12
        let toleranceY = max(1, abs(meanY)) * 1e-12
        guard rangeX > toleranceX, rangeY > toleranceY else {
            return (nil, pairs.count)
        }

        var covariance = 0.0
        var varianceX = 0.0
        var varianceY = 0.0

        for (x, y) in pairs {
            let dx = x - meanX
            let dy = y - meanY
            covariance += dx * dy
            varianceX += dx * dx
            varianceY += dy * dy
        }

        guard varianceX > 0, varianceY > 0 else {
            return (nil, pairs.count)
        }

        let value = covariance / sqrt(varianceX * varianceY)
        guard value.isFinite else { return (nil, pairs.count) }
        return (min(1, max(-1, value)), pairs.count)
    }

    static func coefficientFromPrices(
        first: [Date: Decimal],
        second: [Date: Decimal],
        minimumObservations: Int = minimumObservations
    ) -> (value: Double?, count: Int) {
        let commonDates = Set(first.keys).intersection(second.keys).sorted()
        guard commonDates.count > 1 else { return (nil, 0) }
        var firstReturns: [Date: Double] = [:]
        var secondReturns: [Date: Double] = [:]
        for index in 1..<commonDates.count {
            let previousDate = commonDates[index - 1]
            let currentDate = commonDates[index]
            guard let firstPrevious = first[previousDate],
                  let firstCurrent = first[currentDate],
                  let secondPrevious = second[previousDate],
                  let secondCurrent = second[currentDate] else { continue }
            let firstBase = NSDecimalNumber(decimal: firstPrevious).doubleValue
            let firstValue = NSDecimalNumber(decimal: firstCurrent).doubleValue
            let secondBase = NSDecimalNumber(decimal: secondPrevious).doubleValue
            let secondValue = NSDecimalNumber(decimal: secondCurrent).doubleValue
            guard firstBase.isFinite, firstValue.isFinite,
                  secondBase.isFinite, secondValue.isFinite,
                  firstBase > 0, firstValue > 0,
                  secondBase > 0, secondValue > 0 else { continue }
            firstReturns[currentDate] = firstValue / firstBase - 1
            secondReturns[currentDate] = secondValue / secondBase - 1
        }
        return coefficient(
            first: firstReturns,
            second: secondReturns,
            minimumObservations: minimumObservations
        )
    }

    static func matrix(
        holdings: [PortfolioCorrelationHolding],
        minimumObservations: Int = minimumObservations
    ) -> [PortfolioCorrelationCell] {
        var cells: [PortfolioCorrelationCell] = []

        for firstIndex in holdings.indices {
            for secondIndex in firstIndex..<holdings.count {
                let first = holdings[firstIndex]
                let second = holdings[secondIndex]
                // Both assets use the same shared price dates, so a missing
                // quote cannot disguise a multi-day move as a daily return.
                let result = coefficientFromPrices(
                    first: first.prices,
                    second: second.prices,
                    minimumObservations: minimumObservations
                )
                cells.append(
                    PortfolioCorrelationCell(
                        firstStockID: first.stockID,
                        secondStockID: second.stockID,
                        firstSymbol: first.symbol,
                        secondSymbol: second.symbol,
                        coefficient: result.value,
                        observationCount: result.count
                    )
                )
            }
        }
        return cells
    }
}

// MARK: - Data service

struct PortfolioDiversificationService {
    func analyseAsync(
        portfolioObjectIDs: [NSManagedObjectID],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date = Date(),
        persistentStoreCoordinator: NSPersistentStoreCoordinator
    ) async throws -> PortfolioDiversificationReport {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PortfolioDiversificationReport, Error>) in
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = persistentStoreCoordinator
            context.perform {
                do {
                    let portfolios = portfolioObjectIDs.compactMap {
                        try? context.existingObject(with: $0) as? Portfolio
                    }.filter { !$0.isArchived }
                    let report = try self.analyse(portfolios: portfolios, selectedPortfolioID: selectedPortfolioID, period: period, asOf: date, in: context)
                    continuation.resume(returning: report)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func convertToGBP(
        _ price: Decimal,
        currencyCode: String,
        on date: Date,
        context: NSManagedObjectContext,
        lookup: ExchangeRateLookupService
    ) -> Decimal? {
        guard price > .zero else { return nil }
        if MarketDataCurrencyCode.isPence(currencyCode) {
            return price / 100
        }
        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        guard currency != "GBP" else { return price }
        guard let rate = try? lookup.rate(
            from: currency,
            to: "GBP",
            on: date,
            in: context
        ), rate > .zero else { return nil }
        return price * rate
    }

    func analyse(
        portfolios: [Portfolio],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> PortfolioDiversificationReport {
        let active = portfolios.filter { portfolio in
            guard !portfolio.isArchived else { return false }
            guard let selectedPortfolioID else { return true }
            return portfolio.id == selectedPortfolioID
        }
        let holdingsRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingsRequest.predicate = NSPredicate(format: "portfolio IN %@", active)
        let currentHoldings = try context.fetch(holdingsRequest)
        let stocks = Array(Set(currentHoldings.compactMap(\.stock)))
        let startDate = period.startDate(asOf: date)

        let priceRequest = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        priceRequest.predicate = NSPredicate(
            format: "stock IN %@ AND tradingDate >= %@ AND tradingDate < %@",
            stocks,
            UTCDateBoundary.startOfDay(for: startDate) as NSDate,
            UTCDateBoundary.endExclusive(for: date) as NSDate
        )
        priceRequest.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: true),
            NSSortDescriptor(key: "fetchedAt", ascending: true)
        ]
        priceRequest.relationshipKeyPathsForPrefetching = ["stock"]
        let bars = try context.fetch(priceRequest)

        var pricesByStock: [UUID: [Date: Decimal]] = [:]
        let exchangeLookup = ExchangeRateLookupService()
        for bar in bars {
            guard let stock = bar.stock,
                  let stockID = stock.id,
                  let date = bar.tradingDate else { continue }
            let rawPrice = (bar.adjustedClosePrice ?? bar.closePrice)?.decimalValue ?? .zero
            guard rawPrice > .zero else { continue }
            let currency = bar.currencyCode ?? stock.currencyCode ?? "GBP"
            let day = UTCDateBoundary.startOfDay(for: date)
            guard let gbpPrice = Self.convertToGBP(
                rawPrice,
                currencyCode: currency,
                on: day,
                context: context,
                lookup: exchangeLookup
            ) else { continue }
            pricesByStock[stockID, default: [:]][day] = gbpPrice
        }

        var benchmarkIndexByID: [UUID: MarketIndex] = [:]
        for portfolio in active {
            let links = portfolio.benchmarks?.allObjects as? [PortfolioBenchmark] ?? []
            for link in links {
                guard let index = link.marketIndex, let id = index.id else { continue }
                benchmarkIndexByID[id] = index
            }
        }
        let benchmarkIndices = Array(benchmarkIndexByID.values)

        var benchmarkPrices: [UUID: [Date: Decimal]] = [:]
        if !benchmarkIndices.isEmpty {
            let indexRequest = NSFetchRequest<IndexPriceBar>(entityName: "IndexPriceBar")
            indexRequest.predicate = NSPredicate(
                format: "marketIndex IN %@ AND tradingDate >= %@ AND tradingDate < %@",
                benchmarkIndices,
                UTCDateBoundary.startOfDay(for: startDate) as NSDate,
                UTCDateBoundary.endExclusive(for: date) as NSDate
            )
            indexRequest.sortDescriptors = [
                NSSortDescriptor(key: "tradingDate", ascending: true),
                NSSortDescriptor(key: "fetchedAt", ascending: true)
            ]
            for bar in try context.fetch(indexRequest) {
                guard let index = bar.marketIndex,
                      let indexID = index.id,
                      bar.returnType == index.providerReturnType,
                      let tradingDate = bar.tradingDate,
                      let storedValue = bar.indexValue else { continue }
                let day = UTCDateBoundary.startOfDay(for: tradingDate)
                guard let gbpValue = Self.convertToGBP(
                    storedValue.decimalValue,
                    currencyCode: index.currencyCode ?? "GBP",
                    on: day,
                    context: context,
                    lookup: exchangeLookup
                ) else { continue }
                benchmarkPrices[indexID, default: [:]][day] = gbpValue
            }
        }

        let valuationService = PortfolioMarketValuationService()
        var valueByStock: [UUID: Decimal] = [:]
        for portfolio in active {
            let valuation = try valuationService.calculate(for: portfolio, asOf: date, in: context)
            for holding in valuation.holdings {
                guard let value = holding.marketValueGBP, value > .zero else { continue }
                valueByStock[holding.stockID, default: .zero] += value
            }
        }

        let stockByID = Dictionary(
            stocks.compactMap { stock in stock.id.map { ($0, stock) } },
            uniquingKeysWith: { first, _ in first }
        )
        let heldStockIDs = Set(currentHoldings.compactMap { $0.stock?.id })
        let pricedIDs = Set(valueByStock.keys)
        let pricedHoldings = pricedIDs.compactMap { stockID -> PortfolioCorrelationHolding? in
            guard let stock = stockByID[stockID], let symbol = stock.symbol else { return nil }
            return PortfolioCorrelationHolding(
                stockID: stockID,
                symbol: symbol,
                companyName: stock.companyName ?? symbol,
                countryCode: stock.countryCode.flatMap {
                    Locale.current.localizedString(forRegionCode: $0) ?? $0
                } ?? "",
                sector: stock.value(forKey: "sectorCategory") as? String,
                marketValueGBP: valueByStock[stockID] ?? .zero,
                prices: pricesByStock[stockID] ?? [:]
            )
        }.sorted { $0.marketValueGBP > $1.marketValueGBP }

        let totalValue = pricedHoldings.reduce(Decimal.zero) { $0 + $1.marketValueGBP }
        let unpricedCount = max(0, heldStockIDs.count - pricedHoldings.count)
        let coverage = heldStockIDs.isEmpty ? 100.0
            : Double(pricedHoldings.count) / Double(heldStockIDs.count) * 100

        func exposure(_ key: (PortfolioCorrelationHolding) -> String) -> [PortfolioExposureItem] {
            guard totalValue > .zero else { return [] }
            let grouped = Dictionary(grouping: pricedHoldings) { holding in
                let value = key(holding).trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? "Unknown" : value
            }
            return grouped.map { name, holdings in
                let value = holdings.reduce(Decimal.zero) { $0 + $1.marketValueGBP }
                return PortfolioExposureItem(
                    name: name,
                    valueGBP: value,
                    percentage: NSDecimalNumber(decimal: value / totalValue * 100).doubleValue
                )
            }.sorted { $0.valueGBP > $1.valueGBP }
        }

        let benchmarkComparisons = benchmarkIndices.compactMap { index -> PortfolioBenchmarkCorrelation? in
            guard let indexID = index.id else { return nil }
            let cells = pricedHoldings.map { holding in
                let result = PortfolioCorrelationCalculator.coefficientFromPrices(
                    first: holding.prices,
                    second: benchmarkPrices[indexID] ?? [:]
                )
                return PortfolioCorrelationCell(
                    firstStockID: holding.stockID,
                    secondStockID: indexID,
                    firstSymbol: holding.symbol,
                    secondSymbol: index.name ?? index.symbol ?? "Benchmark",
                    coefficient: result.value,
                    observationCount: result.count
                )
            }
            return PortfolioBenchmarkCorrelation(
                marketIndexID: indexID,
                name: index.name ?? index.symbol ?? "Benchmark",
                cells: cells
            )
        }

        return PortfolioDiversificationReport(
            holdings: pricedHoldings,
            correlations: PortfolioCorrelationCalculator.matrix(
                holdings: Array(pricedHoldings.prefix(12))
            ),
            benchmarkCorrelations: benchmarkComparisons,
            countryExposure: exposure(\.countryCode),
            sectorExposure: exposure { $0.sector ?? "Unknown" },
            totalMarketValueGBP: totalValue,
            pricedHoldingCount: pricedHoldings.count,
            unpricedHoldingCount: unpricedCount,
            priceCoveragePercentage: coverage,
            period: period,
            minimumObservations: PortfolioCorrelationCalculator.minimumObservations
        )
    }
}

// MARK: - Dashboard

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
                    exposureSection(title: "Sector exposure", items: report.sectorExposure)
                    exposureSection(title: "Geographical exposure", items: report.countryExposure)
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
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh diversification")
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: period) { _ in refresh() }
        .onChange(of: selectedPortfolioID) { _ in refresh() }
        .onChange(of: activePortfolios.compactMap(\.id)) { _ in
            if let selectedPortfolioID,
               !activePortfolios.contains(where: { $0.id == selectedPortfolioID }) {
                self.selectedPortfolioID = nil
            }
            refresh()
        }
    }

    private func refresh() {
        let objectIDs = selectedPortfolios.map(\.objectID)
        let coordinator = context.persistentStoreCoordinator
        guard !objectIDs.isEmpty, let coordinator else {
            report = nil
            isLoading = false
            return
        }
        let requestID = UUID()
        refreshRequestID = requestID
        isLoading = true
        errorMessage = nil
        Task {
            do {
                let result = try await PortfolioDiversificationService().analyseAsync(
                    portfolioObjectIDs: objectIDs,
                    selectedPortfolioID: selectedPortfolioID,
                    period: period,
                    persistentStoreCoordinator: coordinator
                )
                await MainActor.run {
                    guard refreshRequestID == requestID else { return }
                    report = result
                    isLoading = false
                }
            } catch {
                await MainActor.run {
                    guard refreshRequestID == requestID else { return }
                    errorMessage = error.localizedDescription
                    isLoading = false
                }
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
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func correlationSection(_ report: PortfolioDiversificationReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Correlation heatmap").font(.headline)
            if report.holdings.isEmpty {
                Text("No priced holdings are available.")
                    .foregroundStyle(.secondary)
            } else if report.holdings.count > 12 {
                Text("The heatmap is limited to the 12 largest priced holdings. Exposure calculations include all priced holdings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            let visibleHoldings = Array(report.holdings.prefix(12))
            let visibleIDs = Set(visibleHoldings.map(\.stockID))
            let cells = report.correlations.filter {
                visibleIDs.contains($0.firstStockID) && visibleIDs.contains($0.secondStockID)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: visibleHoldings.count + 1), spacing: 3) {
                Text("")
                ForEach(visibleHoldings) { holding in
                    Text(holding.symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                        .rotationEffect(.degrees(-45))
                        .frame(height: 42)
                }
                ForEach(visibleHoldings) { rowHolding in
                    Text(rowHolding.symbol)
                        .font(.system(size: 9, weight: .semibold))
                        .lineLimit(1)
                    ForEach(visibleHoldings) { columnHolding in
                        let cell = cells.first {
                            ($0.firstStockID == rowHolding.stockID && $0.secondStockID == columnHolding.stockID)
                            || ($0.firstStockID == columnHolding.stockID && $0.secondStockID == rowHolding.stockID)
                        }
                        Button {
                            selectedCell = cell
                        } label: {
                            Text(cell?.coefficient.map { String(format: "%.2f", $0) } ?? "—")
                                .font(.system(size: 9, weight: .medium, design: .rounded))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(correlationColour(cell?.coefficient))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .disabled(cell == nil)
                        .accessibilityLabel("\(rowHolding.symbol) and \(columnHolding.symbol), \(cell?.coefficient.map { String(format: "%.2f", $0) } ?? "insufficient data"), \(cell?.observationCount ?? 0) observations")
                    }
                }
            }
            if let selectedCell {
                Text("\(selectedCell.firstSymbol) / \(selectedCell.secondSymbol): \(selectedCell.coefficient.map { String(format: "%.3f", $0) } ?? "Insufficient data") · \(selectedCell.observationCount) aligned observations")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("−1 Strong negative")
                Spacer()
                Text("0")
                Spacer()
                Text("+1 Strong positive")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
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
            Text("Benchmark correlations use the selected index return series and GBP-converted prices where exchange-rate history is available. Missing FX or index observations reduce coverage.")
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

    private func exposureSection(title: String, items: [PortfolioExposureItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            Text("Percentages are based on holdings with an available current valuation.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text("No exposure data available.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name)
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
