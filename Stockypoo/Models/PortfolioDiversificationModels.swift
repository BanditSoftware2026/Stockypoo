import Foundation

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
    var availablePriceCount: Int = 0
    var unavailableReason: String?
    var id: UUID { marketIndexID }
}

struct PortfolioIndexBarDiagnostics {
    var fetched = 0
    var returnTypeMismatch = 0
    var missingValue = 0
    var missingExchangeRate = 0
    var usable = 0

    var unavailableReason: String? {
        guard usable == 0 else { return nil }
        
        if fetched == 0 {
            return "No index prices have been imported for this period. Use the refresh button to import them."
        }
        if returnTypeMismatch == fetched {
            return "Stored index prices use a different return type from the one selected for this index."
        }
        if missingExchangeRate > 0 {
            return "Exchange rates are missing, so index prices could not be converted to GBP."
        }
        return "No usable index prices were found for this period."
    }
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
    /// Start of the requested window, used to tell whether stored price
    /// history actually reaches back that far.
    var requestedStartDate: Date?
}

/// Whether stored price history reaches back to the start of the selected
/// period. Providers and plans can limit history, so a 3Y or 5Y request may
/// really be calculated over a shorter window.
struct PortfolioHistoryCoverage: Equatable {
    let holdingCount: Int
    /// Holdings whose first price is later than the requested start.
    let lateHoldingCount: Int
    /// The latest first-price date among those holdings.
    let latestLateStart: Date?

    var isTruncated: Bool { lateHoldingCount > 0 }

    /// A first price a few days after the requested start is normal (weekends,
    /// holidays) and is not treated as missing history.
    static func evaluate(
        requestedStart: Date,
        firstPriceDates: [Date],
        toleranceDays: Int = 7
    ) -> PortfolioHistoryCoverage {
        let tolerance = TimeInterval(toleranceDays) * 86_400
        let late = firstPriceDates.filter {
            $0.timeIntervalSince(requestedStart) > tolerance
        }
        return PortfolioHistoryCoverage(
            holdingCount: firstPriceDates.count,
            lateHoldingCount: late.count,
            latestLateStart: late.max()
        )
    }
}

// MARK: - Calculation input

/// The stock attributes the diversification report needs, copied out of Core Data.
struct PortfolioDiversificationStockInfo: Equatable {
    let symbol: String?
    let companyName: String?
    let countryCode: String?
    let sector: String?
}

/// A benchmark index with the name shown to the user.
struct PortfolioDiversificationBenchmarkInfo: Equatable {
    let indexID: UUID
    let name: String
}

/// Everything the report calculation needs, already loaded and converted to
/// GBP, so the calculation itself has no Core Data dependency.
struct PortfolioDiversificationInput {
    let period: PortfolioCorrelationPeriod
    let requestedStartDate: Date
    /// Every stock held in the selected portfolios, priced or not.
    let heldStockIDs: Set<UUID>
    let stocksByID: [UUID: PortfolioDiversificationStockInfo]
    /// Current GBP market value per stock, for stocks that have a valuation.
    let valueByStock: [UUID: Decimal]
    let pricesByStock: [UUID: [Date: Decimal]]
    /// In display order.
    let benchmarks: [PortfolioDiversificationBenchmarkInfo]
    let benchmarkPrices: [UUID: [Date: Decimal]]
    let indexDiagnostics: [UUID: PortfolioIndexBarDiagnostics]
}
