import Foundation
import CoreData

enum PortfolioRiskPeriod: String, CaseIterable, Identifiable {
    case oneMonth = "1M"
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case threeYears = "3Y"
    case fiveYears = "5Y"
    case all = "All"

    var id: String { rawValue }

    func startDate(asOf date: Date) -> Date? {
        guard self != .all else { return nil }
        let components: DateComponents
        switch self {
        case .oneMonth: components = DateComponents(month: -1)
        case .threeMonths: components = DateComponents(month: -3)
        case .sixMonths: components = DateComponents(month: -6)
        case .oneYear: components = DateComponents(year: -1)
        case .threeYears: components = DateComponents(year: -3)
        case .fiveYears: components = DateComponents(year: -5)
        case .all: return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(byAdding: components, to: date)
    }
}

struct PortfolioRiskValuePoint {
    let date: Date
    let valueGBP: Decimal

    static func latestPerUTCDay(
        from points: [PortfolioRiskValuePoint]
    ) -> [PortfolioRiskValuePoint] {
        var latestByDay: [Date: PortfolioRiskValuePoint] = [:]
        for point in points {
            let day = UTCDateBoundary.startOfDay(for: point.date)
            if let existing = latestByDay[day], existing.date > point.date {
                continue
            }
            latestByDay[day] = point
        }
        return latestByDay.values.sorted { $0.date < $1.date }
    }
}

enum PortfolioRiskInceptionDay {
    static func inceptionDay(
        for portfolio: Portfolio,
        localCalendar: Calendar = .current
    ) -> Date {
        if let startDate = portfolio.startDate {
            let components = localCalendar.dateComponents(
                [.year, .month, .day],
                from: startDate
            )
            var utcCalendar = Calendar(identifier: .gregorian)
            utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
            return utcCalendar.date(from: components)!
        }
        if let createdAt = portfolio.createdAt {
            return UTCDateBoundary.startOfDay(for: createdAt)
        }
        return .distantPast
    }
}

struct PortfolioRiskReturnObservation {
    let date: Date
    let dailyReturn: Double
    let startingValueGBP: Double
}

struct PortfolioRiskDrawdownPoint: Identifiable {
    let date: Date
    let percentage: Double
    var id: Date { date }
}

struct PortfolioRiskMetrics {
    let annualisedVolatilityPercent: Double
    let maximumDrawdownPercent: Double
    let currentDrawdownPercent: Double
    let maximumDrawdownDate: Date
    let observationCount: Int
    let drawdownSeries: [PortfolioRiskDrawdownPoint]
}

struct PortfolioRiskHoldingExposure: Identifiable {
    let stockID: UUID
    let symbol: String
    let companyName: String
    let countryCode: String
    let assetType: String
    var beta: Double? = nil
    var valueGBP: Decimal
    var weightPercent: Double = 0

    var id: UUID { stockID }
}

struct PortfolioRiskAllocation: Identifiable {
    let label: String
    let valueGBP: Decimal
    let weightPercent: Double
    var id: String { label }
}

struct PortfolioRiskConcentration {
    let holdings: [PortfolioRiskHoldingExposure]
    let countryAllocations: [PortfolioRiskAllocation]
    let cashGBP: Decimal
    let totalValueGBP: Decimal
    let largestHoldingPercent: Double
    let topFiveHoldingsPercent: Double
    let unpricedHoldingCount: Int
    let stalePriceCount: Int

    var hasIncompleteValuation: Bool {
        unpricedHoldingCount > 0
    }
}

/// One portfolio's current priced holdings and cash, before any merging.
struct PortfolioRiskPortfolioExposure {
    let portfolioID: UUID
    let name: String
    let holdings: [PortfolioRiskHoldingExposure]
    let cashGBP: Decimal
    let unpricedHoldingCount: Int
    let stalePriceCount: Int
}

struct PortfolioBeta {
    /// Nil when there is no measurable holding beta and the portfolio is not cash-only.
    let beta: Double?
    /// Share of priced holding value (cash excluded) that has a beta.
    let coveragePercent: Double
    let hasPricedHoldings: Bool
    let unpricedHoldingCount: Int
}

struct PortfolioBetaRow: Identifiable {
    let id: UUID
    let name: String
    let result: PortfolioBeta
}

/// Covers every active portfolio, whichever one is selected.
struct PortfolioBetaReport {
    let combined: PortfolioBeta
    let portfolios: [PortfolioBetaRow]
}

struct PortfolioRiskAnalysisReport {
    let metrics: PortfolioRiskMetrics?
    let concentration: PortfolioRiskConcentration
    let beta: PortfolioBetaReport
    let includedPortfolioCount: Int
    let selectedPortfolioID: UUID?
    let period: PortfolioRiskPeriod
    let periodStartDate: Date?
    let returnObservationCount: Int
}

