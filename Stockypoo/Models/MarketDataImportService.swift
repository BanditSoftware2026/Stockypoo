import Foundation
import CoreData

/// Validation failures found before market data is written to Core Data.
enum MarketDataImportError: Error, LocalizedError {
    case missingSourceIdentifier
    case missingStockCurrency
    case currencyMismatch(expected: String, received: String)
    case tradingDateNotNormalized(Date)
    case duplicateTradingDate(Date)
    case nonPositivePrice(field: String, date: Date)
    case inconsistentOHLC(date: Date)
    case negativeVolume(date: Date)

    var errorDescription: String? {
        switch self {
        case .missingSourceIdentifier:
            return "The market-data source identifier is missing."
        case .missingStockCurrency:
            return "The stock does not have a currency code."
        case let .currencyMismatch(expected, received):
            return "Expected prices in \(expected), but received \(received)."
        case let .tradingDateNotNormalized(date):
            return "The trading date is not normalized to midnight UTC: \(date)."
        case let .duplicateTradingDate(date):
            return "The import contains more than one price for \(date)."
        case let .nonPositivePrice(field, date):
            return "\(field) must be greater than zero for \(date)."
        case let .inconsistentOHLC(date):
            return "The open, high, low and close prices are inconsistent for \(date)."
        case let .negativeVolume(date):
            return "Trading volume cannot be negative for \(date)."
        }
    }
}

/// Counts the records created and refreshed by one import operation.
struct MarketDataImportSummary {
    let insertedCount: Int
    let updatedCount: Int

    var totalCount: Int {
        insertedCount + updatedCount
    }
}

/// Validates normalized daily prices and upserts them into the supplied context.
///
/// A price bar is identified by its stock and exchange trading date. Re-importing
/// a date updates that bar, allowing a provider's later correction to replace
/// the earlier value without creating a duplicate.
///
/// This service deliberately does not save the context. The caller controls
/// the Core Data transaction and decides when to save.
struct MarketDataImportService {

    func importDailyPrices(
        _ points: [MarketDataPricePoint],
        for stock: Stock,
        sourceIdentifier: String,
        in context: NSManagedObjectContext,
        fetchedAt: Date = Date()
    ) throws -> MarketDataImportSummary {

        let source = sourceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            throw MarketDataImportError.missingSourceIdentifier
        }

        guard let stockCurrency = stock.currencyCode?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !stockCurrency.isEmpty else {
            throw MarketDataImportError.missingStockCurrency
        }

        try validate(points, expectedCurrencyCode: stockCurrency)

        guard let earliestDate = points.map(\.tradingDate).min(),
              let latestDate = points.map(\.tradingDate).max() else {
            return MarketDataImportSummary(insertedCount: 0, updatedCount: 0)
        }

        let request = NSFetchRequest<DailyPriceBar>(entityName: "DailyPriceBar")
        request.predicate = NSPredicate(
            format: "stock == %@ AND tradingDate >= %@ AND tradingDate <= %@",
            stock,
            earliestDate as NSDate,
            latestDate as NSDate
        )

        let existingBars = try context.fetch(request)
        var barsByDate: [Date: DailyPriceBar] = [:]

        for bar in existingBars {
            if let date = bar.tradingDate {
                barsByDate[date] = bar
            }
        }

        var insertedCount = 0
        var updatedCount = 0

        for point in points.sorted(by: { $0.tradingDate < $1.tradingDate }) {
            let bar: DailyPriceBar

            if let existingBar = barsByDate[point.tradingDate] {
                bar = existingBar
                updatedCount += 1
            } else {
                bar = DailyPriceBar(context: context)
                bar.id = UUID()
                bar.stock = stock
                bar.tradingDate = point.tradingDate
                insertedCount += 1
                barsByDate[point.tradingDate] = bar
            }

            bar.openPrice = NSDecimalNumber(decimal: point.openPrice)
            bar.highPrice = NSDecimalNumber(decimal: point.highPrice)
            bar.lowPrice = NSDecimalNumber(decimal: point.lowPrice)
            bar.closePrice = NSDecimalNumber(decimal: point.closePrice)
            bar.adjustedClosePrice = point.adjustedClosePrice.map {
                NSDecimalNumber(decimal: $0)
            }
            bar.volume = point.volume
            bar.currencyCode = stockCurrency.uppercased()
            bar.sourceIdentifier = source
            bar.fetchedAt = fetchedAt
        }

        return MarketDataImportSummary(
            insertedCount: insertedCount,
            updatedCount: updatedCount
        )
    }

    private func validate(
        _ points: [MarketDataPricePoint],
        expectedCurrencyCode: String
    ) throws {

        let expectedCurrency = expectedCurrencyCode.uppercased()
        var seenDates = Set<Date>()

        for point in points {
            let receivedCurrency = point.currencyCode
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()

            guard receivedCurrency == expectedCurrency else {
                throw MarketDataImportError.currencyMismatch(
                    expected: expectedCurrency,
                    received: receivedCurrency
                )
            }

            guard isMidnightUTC(point.tradingDate) else {
                throw MarketDataImportError.tradingDateNotNormalized(point.tradingDate)
            }

            guard seenDates.insert(point.tradingDate).inserted else {
                throw MarketDataImportError.duplicateTradingDate(point.tradingDate)
            }

            let prices: [(String, Decimal)] = [
                ("Open", point.openPrice),
                ("High", point.highPrice),
                ("Low", point.lowPrice),
                ("Close", point.closePrice)
            ]

            for (field, price) in prices where price <= .zero {
                throw MarketDataImportError.nonPositivePrice(
                    field: field,
                    date: point.tradingDate
                )
            }

            if let adjustedClose = point.adjustedClosePrice,
               adjustedClose <= .zero {
                throw MarketDataImportError.nonPositivePrice(
                    field: "Adjusted close",
                    date: point.tradingDate
                )
            }

            guard point.highPrice >= point.openPrice,
                  point.highPrice >= point.closePrice,
                  point.highPrice >= point.lowPrice,
                  point.lowPrice <= point.openPrice,
                  point.lowPrice <= point.closePrice else {
                throw MarketDataImportError.inconsistentOHLC(date: point.tradingDate)
            }

            guard point.volume >= 0 else {
                throw MarketDataImportError.negativeVolume(date: point.tradingDate)
            }
        }
    }

    private func isMidnightUTC(_ date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let components = calendar.dateComponents(
            [.hour, .minute, .second, .nanosecond],
            from: date
        )

        return components.hour == 0
            && components.minute == 0
            && components.second == 0
            && (components.nanosecond ?? 0) == 0
    }
}
