import Foundation

/// Turns loaded data into the diversification report. Pure: no Core Data.
enum PortfolioDiversificationReportBuilder {
    static func build(from input: PortfolioDiversificationInput) -> PortfolioDiversificationReport {
        let pricedHoldings = input.valueByStock.keys.compactMap { stockID -> PortfolioCorrelationHolding? in
            guard let stock = input.stocksByID[stockID], let symbol = stock.symbol else { return nil }
            return PortfolioCorrelationHolding(
                stockID: stockID,
                symbol: symbol,
                companyName: stock.companyName ?? symbol,
                countryCode: stock.countryCode?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? "",
                sector: stock.sector,
                marketValueGBP: input.valueByStock[stockID] ?? .zero,
                prices: input.pricesByStock[stockID] ?? [:]
            )
        }.sorted {
            if $0.marketValueGBP != $1.marketValueGBP { return $0.marketValueGBP > $1.marketValueGBP }
            return $0.symbol < $1.symbol
        }

        let totalValue = pricedHoldings.reduce(Decimal.zero) { $0 + $1.marketValueGBP }
        let unpricedCount = max(0, input.heldStockIDs.count - pricedHoldings.count)
        let coverage = input.heldStockIDs.isEmpty ? 100.0
            : Double(pricedHoldings.count) / Double(input.heldStockIDs.count) * 100

        return PortfolioDiversificationReport(
            holdings: pricedHoldings,
            correlations: PortfolioCorrelationCalculator.matrix(
                holdings: Array(pricedHoldings.prefix(12))
            ),
            benchmarkCorrelations: benchmarkComparisons(for: pricedHoldings, input: input),
            countryExposure: exposure(of: pricedHoldings, totalValue: totalValue, key: \.countryCode),
            sectorExposure: exposure(of: pricedHoldings, totalValue: totalValue) { $0.sector ?? "Unknown" },
            totalMarketValueGBP: totalValue,
            pricedHoldingCount: pricedHoldings.count,
            unpricedHoldingCount: unpricedCount,
            priceCoveragePercentage: coverage,
            period: input.period,
            minimumObservations: PortfolioCorrelationCalculator.minimumObservations,
            requestedStartDate: input.requestedStartDate
        )
    }

    /// Groups holdings by `key` and returns each group's share of the total
    /// value. A blank key is reported as "Unknown". Ties sort by name so the
    /// order is stable between refreshes.
    private static func exposure(
        of holdings: [PortfolioCorrelationHolding],
        totalValue: Decimal,
        key: (PortfolioCorrelationHolding) -> String
    ) -> [PortfolioExposureItem] {
        guard totalValue > .zero else { return [] }
        let grouped = Dictionary(grouping: holdings) { holding in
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
        }.sorted {
            if $0.valueGBP != $1.valueGBP { return $0.valueGBP > $1.valueGBP }
            return $0.name < $1.name
        }
    }

    /// Correlation of every priced holding with each benchmark, using only the
    /// dates both series share.
    private static func benchmarkComparisons(
        for holdings: [PortfolioCorrelationHolding],
        input: PortfolioDiversificationInput
    ) -> [PortfolioBenchmarkCorrelation] {
        input.benchmarks.map { benchmark in
            let cells = holdings.map { holding in
                let result = PortfolioCorrelationCalculator.coefficientFromPrices(
                    first: holding.prices,
                    second: input.benchmarkPrices[benchmark.indexID] ?? [:]
                )
                return PortfolioCorrelationCell(
                    firstStockID: holding.stockID,
                    secondStockID: benchmark.indexID,
                    firstSymbol: holding.symbol,
                    secondSymbol: benchmark.name,
                    coefficient: result.value,
                    observationCount: result.count
                )
            }
            let diagnostics = input.indexDiagnostics[benchmark.indexID] ?? PortfolioIndexBarDiagnostics()
            return PortfolioBenchmarkCorrelation(
                marketIndexID: benchmark.indexID,
                name: benchmark.name,
                cells: cells,
                availablePriceCount: diagnostics.usable,
                unavailableReason: diagnostics.unavailableReason
            )
        }
    }
}
