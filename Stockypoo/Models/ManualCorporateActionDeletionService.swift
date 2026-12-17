import Foundation
import CoreData

/// Removes only user-entered corporate actions and repairs the ledgers that
/// were derived from them. Provider-synchronised events are never eligible.
struct ManualCorporateActionDeletionService {

    func deleteDividend(
        _ event: MarketDividendEvent,
        in context: NSManagedObjectContext
    ) async throws -> String? {
        guard event.sourceIdentifier == ManualDividendService.sourceIdentifier,
              let eventID = event.id else {
            throw ManualCorporateActionDeletionError.notManualEntry
        }

        let eventDate = event.paymentDate ?? event.exDate ?? Date()
        var affectedPortfolios: [NSManagedObjectID: Portfolio] = [:]
        let recordRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
        recordRequest.predicate = NSPredicate(
            format: "dividendEventID == %@",
            eventID as NSUUID
        )

        for record in try context.fetch(recordRequest) {
            if let portfolio = record.portfolio {
                affectedPortfolios[portfolio.objectID] = portfolio
            }
            try deleteDividendTax(for: record, in: context)
            context.delete(record)
        }

        context.delete(event)
        try context.save()

        var processingIssue: String?
        do {
            // Removing a manual entry may expose a matching provider event
            // which was previously suppressed by the manual entry.
            _ = try await DividendAutoProcessingService().processMaturedDividends(
                in: context
            )
        } catch {
            processingIssue = error.localizedDescription
        }

        try refreshPortfolios(
            Array(affectedPortfolios.values),
            from: eventDate,
            in: context
        )
        return processingIssue
    }

    func deleteSplit(
        _ split: StockSplitEvent,
        in context: NSManagedObjectContext
    ) async throws -> String? {
        guard split.sourceIdentifier == ManualStockSplitService.sourceIdentifier,
              let stock = split.stock,
              let effectiveDate = split.effectiveDate else {
            throw ManualCorporateActionDeletionError.notManualEntry
        }

        var affectedPortfolios: [NSManagedObjectID: Portfolio] = [:]
        var earliestAffectedDateByPortfolio: [NSManagedObjectID: Date] = [:]

        let holdingRequest = NSFetchRequest<Holding>(entityName: "Holding")
        holdingRequest.predicate = NSPredicate(format: "stock == %@", stock)
        for holding in try context.fetch(holdingRequest) {
            if let portfolio = holding.portfolio {
                affectedPortfolios[portfolio.objectID] = portfolio
            }
        }

        let tradeRequest = NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction")
        tradeRequest.predicate = NSPredicate(format: "stock == %@", stock)
        for trade in try context.fetch(tradeRequest) {
            if let portfolio = trade.portfolio {
                affectedPortfolios[portfolio.objectID] = portfolio
            }
        }

        // A removed split can change entitlement for every dividend whose
        // ex-date falls on or after the split date. Remove those derived
        // credits and let the normal processor calculate them again.
        let eventRequest = NSFetchRequest<MarketDividendEvent>(entityName: "MarketDividendEvent")
        eventRequest.predicate = NSPredicate(
            format: "stock == %@ AND exDate >= %@",
            stock,
            effectiveDate as NSDate
        )
        let affectedEventIDs = try context.fetch(eventRequest).compactMap(\.id)

        if !affectedEventIDs.isEmpty {
            let dividendRequest = NSFetchRequest<DividendRecord>(entityName: "DividendRecord")
            dividendRequest.predicate = NSPredicate(
                format: "dividendEventID IN %@",
                affectedEventIDs.map { $0 as NSUUID }
            )

            for record in try context.fetch(dividendRequest) {
                if let portfolio = record.portfolio {
                    affectedPortfolios[portfolio.objectID] = portfolio
                    let affectedDate = record.paymentDate ?? effectiveDate
                    earliestAffectedDateByPortfolio[portfolio.objectID] = min(
                        earliestAffectedDateByPortfolio[portfolio.objectID] ?? affectedDate,
                        affectedDate
                    )
                }
                try deleteDividendTax(for: record, in: context)
                context.delete(record)
            }
        }

        context.delete(split)

        // Recalculate each live holding from the corrected trade/split ledger.
        do {
            for portfolio in affectedPortfolios.values {
            let history = try RealisedGainLossService().calculate(
                for: portfolio,
                stock: stock,
                in: context
            )

            let affectedHoldingRequest = NSFetchRequest<Holding>(entityName: "Holding")
            affectedHoldingRequest.fetchLimit = 1
            affectedHoldingRequest.predicate = NSPredicate(
                format: "portfolio == %@ AND stock == %@",
                portfolio,
                stock
            )
            if let holding = try context.fetch(affectedHoldingRequest).first {
                holding.quantity = NSDecimalNumber(decimal: history.endingQuantity)
                holding.totalCostBasisGBP = NSDecimalNumber(
                    decimal: history.endingCostBasisGBP
                )
                holding.averageCostPerShareGBP = NSDecimalNumber(
                    decimal: history.endingQuantity > .zero
                        ? history.endingCostBasisGBP / history.endingQuantity
                        : .zero
                )
                holding.updatedAt = Date()
            }

            // A split can change the cost basis and gain on later sales.
            // Rebuild each affected tax year using the corrected history.
            let affectedTaxDates = Set(history.sales
                .filter { $0.executedAt >= effectiveDate }
                .map { Self.ukTaxYearKey(for: $0.executedAt) })
            for taxYearKey in affectedTaxDates {
                if let sale = history.sales.first(where: {
                    Self.ukTaxYearKey(for: $0.executedAt) == taxYearKey
                }) {
                    _ = try RealisedGainLossProcessingService().process(
                        history,
                        for: portfolio,
                        stock: stock,
                        taxYearDate: sale.executedAt,
                        in: context
                    )
                }
            }
            }
        } catch {
            // A split that would make a later sale impossible must not be removed.
            // Restore the context so the user can correct the dependent ledger first.
            context.rollback()
            throw error
        }

        try context.save()

        var processingIssue: String?
        do {
            _ = try await DividendAutoProcessingService().processMaturedDividends(
                in: context
            )
        } catch {
            processingIssue = error.localizedDescription
        }

        let rebuildStart = earliestAffectedDateByPortfolio.values.min() ?? effectiveDate
        try refreshPortfolios(
            Array(affectedPortfolios.values),
            from: rebuildStart,
            in: context
        )
        return processingIssue
    }

    private func deleteDividendTax(
        for record: DividendRecord,
        in context: NSManagedObjectContext
    ) throws {
        guard let recordID = record.id else { return }
        let request = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
        request.predicate = NSPredicate(
            format: "dividendRecordID == %@",
            recordID as NSUUID
        )
        for taxRecord in try context.fetch(request) {
            context.delete(taxRecord)
        }
    }

    private func refreshPortfolios(
        _ portfolios: [Portfolio],
        from date: Date,
        in context: NSManagedObjectContext
    ) throws {
        let cashHistory = PortfolioCashHistoryService()
        let snapshotService = PortfolioPerformanceSnapshotService()

        for portfolio in portfolios {
            let cash = try cashHistory.cashBalance(
                for: portfolio,
                asOf: Date(),
                in: context
            )
            portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash)

            let taxRequest = NSFetchRequest<TaxTransaction>(entityName: "TaxTransaction")
            taxRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            let taxRecords = try context.fetch(taxRequest)
            let reserve = taxRecords.reduce(Decimal.zero) {
                $0 + (($1.estimatedTaxGBP ?? .zero).decimalValue)
            }
            portfolio.taxReserveGBP = NSDecimalNumber(decimal: reserve)

            try snapshotService.rebuildSnapshots(
                for: portfolio,
                from: date,
                using: cashHistory,
                in: context
            )
        }

        if context.hasChanges {
            try context.save()
        }
    }

    private static func ukTaxYearKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        let year = calendar.component(.year, from: date)
        let start = calendar.date(from: DateComponents(year: year, month: 4, day: 6))!
        let startYear = date >= start ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }
}

enum ManualCorporateActionDeletionError: LocalizedError {
    case notManualEntry

    var errorDescription: String? {
        "Only manually entered dividends and stock splits can be removed here."
    }
}
