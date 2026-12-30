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
        let recordRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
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

        let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        holdingRequest.predicate = NSPredicate(format: "stock == %@", stock)
        for holding in try context.fetch(holdingRequest) {
            if let portfolio = holding.portfolio {
                affectedPortfolios[portfolio.objectID] = portfolio
            }
        }

        let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        tradeRequest.predicate = NSPredicate(format: "stock == %@", stock)
        for trade in try context.fetch(tradeRequest) {
            if let portfolio = trade.portfolio {
                affectedPortfolios[portfolio.objectID] = portfolio
            }
        }

        // A removed split can change entitlement for every dividend whose
        // ex-date falls on or after the split date. Remove those derived
        // credits and let the normal processor calculate them again.
        let eventRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        eventRequest.predicate = NSPredicate(
            format: "stock == %@ AND exDate >= %@",
            stock,
            effectiveDate as NSDate
        )
        let affectedEventIDs = try context.fetch(eventRequest).compactMap(\.id)

        if !affectedEventIDs.isEmpty {
            let dividendRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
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

            let affectedHoldingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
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

    /// Removes a sale the user entered and restores the shares. Sales are only
    /// ever user-entered, so any completed sale in an active portfolio qualifies.
    @MainActor
    func deleteSale(
        _ sale: TradeTransaction,
        in context: NSManagedObjectContext
    ) async throws -> String? {
        guard sale.tradeType == .sell,
              sale.status == .completed,
              let portfolio = sale.portfolio,
              let stock = sale.stock,
              let saleDate = sale.executedAt else {
            throw ManualCorporateActionDeletionError.notManualEntry
        }
        guard !portfolio.isArchived else {
            throw ManualCorporateActionDeletionError.archivedPortfolio
        }
        // Anything already pending must survive a rollback.
        if context.hasChanges { try context.save() }

        do {
            try removeSale(sale, from: portfolio, stock: stock, on: saleDate, in: context)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        var processingIssue: String?
        do {
            _ = try await DividendAutoProcessingService().processMaturedDividends(in: context)
        } catch {
            processingIssue = error.localizedDescription
        }

        try refreshPortfolios([portfolio], from: saleDate, in: context)
        return processingIssue
    }

    private func removeSale(
        _ sale: TradeTransaction,
        from portfolio: Portfolio,
        stock: Stock,
        on saleDate: Date,
        in context: NSManagedObjectContext
    ) throws {
        let cashHistory = PortfolioCashHistoryService()
        let fundedDates = try purchaseDates(for: portfolio, from: saleDate, in: context)
            .filter { try cashHistory.cashBalance(for: portfolio, asOf: $0, in: context) >= .zero }
        // A zero-fee sale that retired the stock is a cash acquisition.
        let reactivatesStock = !stock.isActive
            && (sale.banditFeeGBP ?? .zero).decimalValue == .zero

        if let bankEntry = sale.banditBankEntry {
            context.delete(bankEntry)
        }
        context.delete(sale) // Its tax records cascade.
        context.processPendingChanges()

        let history = try RealisedGainLossService().calculate(
            for: portfolio,
            stock: stock,
            in: context
        )
        try rebuildCapitalGains(
            history, for: portfolio, stock: stock, removedSaleDate: saleDate, in: context
        )

        // Checked before later dividends are removed: with more shares held,
        // recalculated dividends can only add to this cash.
        for date in fundedDates {
            let cash = try cashHistory.cashBalance(for: portfolio, asOf: date, in: context)
            guard cash >= .zero else {
                throw ManualCorporateActionDeletionError.saleProceedsSpent
            }
        }

        try deleteDividends(of: stock, in: portfolio, exDateAfter: saleDate, context: context)
        try updateHolding(for: portfolio, stock: stock, from: history, in: context)
        if reactivatesStock { stock.isActive = true }
    }

    private func purchaseDates(
        for portfolio: Portfolio,
        from date: Date,
        in context: NSManagedObjectContext
    ) throws -> [Date] {
        let request: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND statusRawValue == %@ AND tradeTypeRawValue == %@ AND executedAt >= %@",
            portfolio,
            TransactionStatus.completed.rawValue,
            TradeType.buy.rawValue,
            date as NSDate
        )
        return try context.fetch(request).compactMap(\.executedAt)
    }

    private func rebuildCapitalGains(
        _ history: RealisedGainLossSummary,
        for portfolio: Portfolio,
        stock: Stock,
        removedSaleDate: Date,
        in context: NSManagedObjectContext
    ) throws {
        var taxDates = try Section104TaxYearResolver().saleDates(
            for: stock,
            from: removedSaleDate,
            in: context
        )
        // The removed sale may have been the only one in its tax year.
        let removedYear = Section104.taxYearLabel(for: removedSaleDate)
        if !taxDates.contains(where: { Section104.taxYearLabel(for: $0) == removedYear }) {
            taxDates.append(removedSaleDate)
        }
        for taxDate in taxDates.sorted() {
            _ = try RealisedGainLossProcessingService().process(
                history,
                for: portfolio,
                stock: stock,
                taxYearDate: taxDate,
                in: context
            )
        }
    }

    /// A sale reduces entitlement only for ex-dates after it.
    private func deleteDividends(
        of stock: Stock,
        in portfolio: Portfolio,
        exDateAfter date: Date,
        context: NSManagedObjectContext
    ) throws {
        let eventRequest: NSFetchRequest<MarketDividendEvent> = MarketDividendEvent.fetchRequest()
        eventRequest.predicate = NSPredicate(
            format: "stock == %@ AND exDate > %@", stock, date as NSDate
        )
        let eventIDs = try context.fetch(eventRequest).compactMap(\.id)

        let recordRequest: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
        recordRequest.predicate = NSPredicate(
            format: "portfolio == %@ AND dividendEventID IN %@",
            portfolio,
            eventIDs.map { $0 as NSUUID }
        )
        for record in try context.fetch(recordRequest) {
            try deleteDividendTax(for: record, in: context)
            context.delete(record)
        }
    }

    private func updateHolding(
        for portfolio: Portfolio,
        stock: Stock,
        from history: RealisedGainLossSummary,
        in context: NSManagedObjectContext
    ) throws {
        let request: NSFetchRequest<Holding> = Holding.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "portfolio == %@ AND stock == %@", portfolio, stock)
        guard let holding = try context.fetch(request).first else { return }

        let quantity = history.endingQuantity
        let cost = history.endingCostBasisGBP
        holding.quantity = NSDecimalNumber(decimal: quantity)
        holding.totalCostBasisGBP = NSDecimalNumber(decimal: cost)
        holding.averageCostPerShareGBP = NSDecimalNumber(
            decimal: quantity > .zero ? cost / quantity : .zero
        )
        holding.updatedAt = Date()
    }

    private func deleteDividendTax(
        for record: DividendRecord,
        in context: NSManagedObjectContext
    ) throws {
        guard let recordID = record.id else { return }
        let request: NSFetchRequest<TaxTransaction> = TaxTransaction.fetchRequest()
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
            let cash = try cashHistory.currentCashBalance(
                for: portfolio,
                in: context
            )
            portfolio.cashBalanceGBP = NSDecimalNumber(decimal: cash)

            try portfolio.refreshTaxPaidTotal(in: context)

            try snapshotService.repairSnapshots(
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
    case archivedPortfolio
    case saleProceedsSpent

    var errorDescription: String? {
        switch self {
        case .notManualEntry:
            return "Only manually entered dividends, stock splits and sales can be removed here."
        case .archivedPortfolio:
            return "Sales in an archived portfolio cannot be removed."
        case .saleProceedsSpent:
            return "A later purchase used the money from this sale, so it cannot be removed."
        }
    }
}
