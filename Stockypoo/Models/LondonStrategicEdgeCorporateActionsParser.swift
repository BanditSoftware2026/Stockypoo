//
//  LondonStrategicEdgeCorporateActionsParser.swift
//  Stockypoo
//
//  Created by graeme carmichael on 17/12/2026.
//

import Foundation

/// Turns a get_corporate_actions result into Stockypoo's event types.
enum LondonStrategicEdgeCorporateActionsParser {
    static func parse(_ response: [String: Any]) throws -> LondonStrategicEdgeCorporateActions {
        guard let dividendData = response["dividends"] as? [String: Any] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "get_corporate_actions did not contain a dividends object. Keys: \(response.keys.sorted().joined(separator: ", "))."
            )
        }
        let dividends = try dividendEvents(from: dividendData)

        guard let splitRows = response["splits"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP corporate-actions response was missing its splits array."
            )
        }

        let splits = splitRows
            .compactMap { split(from: $0) }
            .sorted { $0.effectiveDate < $1.effectiveDate }

        return LondonStrategicEdgeCorporateActions(dividends: dividends, splits: splits)
    }

    /// Shows what the provider sent in place of a status, without any row data.
    private static func summary(of data: [String: Any]) -> String {
        let fields = data
            .filter { $0.key != "rows" }
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(String(String(describing: $0.value).prefix(200)))" }
        return fields.isEmpty ? "no fields" : fields.joined(separator: ", ")
    }

    // MARK: - Rows

    private static func dividendEvents(
        from data: [String: Any]
    ) throws -> [MarketDataDividendEvent] {
        let status = data["status"] as? String

        // The provider's way of saying a listing has no dividends.
        if status == "none", (data["count"] as? NSNumber)?.intValue == 0 {
            return []
        }
        guard status == "ok" else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP dividend catalogue status was not ok. It returned: \(summary(of: data))"
            )
        }
        guard let unit = data["unit"] as? String,
              let rows = data["rows"] as? [[String: Any]] else {
            throw LondonStrategicEdgeError.invalidMCPResponse(
                "The MCP dividend catalogue was missing its unit or rows array."
            )
        }

        let currencyCode = MarketDataCurrencyCode.normalized(unit)
        return rows
            .compactMap { dividend(from: $0, currencyCode: currencyCode) }
            .sorted { $0.exDate < $1.exDate }
    }

    private static func dividend(
        from row: [String: Any],
        currencyCode: String
    ) -> MarketDataDividendEvent? {
        guard let exDate = date(row["ex_date"]),
              let amount = decimal(row["amount"]),
              amount > .zero else {
            return nil
        }
        return MarketDataDividendEvent(
            exDate: exDate,
            amountPerShare: amount,
            currencyCode: currencyCode,
            paymentDate: date(row["payment_date"]),
            recordDate: date(row["record_date"]),
            // Preserve provider classification for forecasting. Special
            // dividends remain cash events for payment processing.
            eventTypeRawValue: "cash",
            dividendType: string(row["dividend_type"]),
            frequency: integer(row["frequency"])
        )
    }

    private static func split(from row: [String: Any]) -> MarketDataStockSplitEvent? {
        guard let effectiveDate = date(row["date"]),
              let volumeFactor = decimal(row["volume_factor"]),
              volumeFactor > .zero,
              volumeFactor != Decimal(1) else {
            return nil
        }
        // The volume factor is the new-share / old-share multiplier.
        // It also represents the additional shares in a bonus issue.
        return MarketDataStockSplitEvent(
            effectiveDate: effectiveDate,
            numerator: volumeFactor,
            denominator: Decimal(1),
            actionTypeRawValue: string(row["type"])
        )
    }

    // MARK: - Values

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return dateFormatter.date(from: text)
    }

    private static func decimal(_ value: Any?) -> Decimal? {
        guard let number = value as? NSNumber else { return nil }
        return Decimal(string: number.stringValue, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        guard let text = string(value) else { return nil }
        return Int(text)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()
}
