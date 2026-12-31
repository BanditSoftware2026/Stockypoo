//
//  Section104GainCalculator.swift
//  Stockypoo
//
//  Core Data adapter for the Section104 engine. For one stock it gathers every
//  completed trade from EVERY portfolio, the stock's split events and each portfolio's
//  reviewed opening balance, then returns the realised gain for each sale using the
//  UK same-day, 30-day and Section 104 pool rules.
//
//  Simulated portfolios are treated as one beneficial owner, so a stock is pooled
//  across all of them. The service does not create records or save the context.
//  RealisedGainLossProcessingService turns the results into TaxTransaction records.
//

import Foundation
import CoreData

enum Section104Error: Error, LocalizedError, Equatable {
    case unmatchedDisposal(transactionID: UUID, quantity: Decimal)

    var errorDescription: String? {
        switch self {
        case .unmatchedDisposal(_, let quantity):
            return "A sale of \(quantity) shares could not be matched to any holding. "
                + "Check the trade, split and opening-balance history for this investment."
        }
    }
}

extension Section104.MatchRule {
    var title: String {
        switch self {
        case .sameDay: return "Same-day rule"
        case .thirtyDay: return "30-day rule"
        case .pool: return "Section 104 pool"
        }
    }

    func explanation(for assetType: AssetType) -> String {
        let units = assetType.unitNamePlural
        switch self {
        case .sameDay:
            return "Matched to \(units) bought on the same day."
        case .thirtyDay:
            return "Matched to \(units) bought within 30 days after the sale."
        case .pool:
            return "Average cost of the \(units) you already held, across all portfolios."
        }
    }
}

/// Plain-language breakdown of how one sale's gain was worked out.
/// Derived on demand from the ledger, never stored.
struct Section104SaleExplanation {
    struct Line: Identifiable {
        let id = UUID()
        let rule: Section104.MatchRule
        /// Shares, in the units that applied on the day of the sale.
        let quantity: Decimal
        let costGBP: Decimal

        var costPerShareGBP: Decimal { quantity > .zero ? costGBP / quantity : .zero }
    }

    /// nil for a preview of a sale that has not been recorded.
    let transactionID: UUID?
    let quantity: Decimal
    let netProceedsGBP: Decimal
    let allowableCostGBP: Decimal
    let gainGBP: Decimal
    let lines: [Line]
}

struct Section104StockHistory {
    /// One result per completed sale of the stock, in any portfolio, oldest first.
    let sales: [RealisedSaleResult]
    /// Breakdown per sale, keyed by transaction ID.
    let explanations: [UUID: Section104SaleExplanation]
    /// Pool state after the last entry, in current share units.
    let endingPoolQuantity: Decimal
    let endingPoolCostBasisGBP: Decimal
}

struct Section104GainCalculator {

    private struct SaleDetails {
        let quantity: Decimal
        let gross: Decimal
        let fee: Decimal
    }

    private struct Ledger {
        var entries: [Section104.Entry]
        var splits: [Section104.Split]
        var saleDetails: [UUID: SaleDetails]
    }

    func calculate(
        for stock: Stock,
        in context: NSManagedObjectContext
    ) throws -> Section104StockHistory {
        let ledger = try gatherLedger(for: stock, in: context)
        let output = Section104.calculate(
            Section104.normalised(ledger.entries, splits: ledger.splits)
        )

        var sales: [RealisedSaleResult] = []
        var explanations: [UUID: Section104SaleExplanation] = [:]
        for disposal in output.disposals {
            if disposal.unmatchedQuantity > .zero {
                throw Section104Error.unmatchedDisposal(
                    transactionID: disposal.id,
                    quantity: disposal.unmatchedQuantity
                )
            }
            guard let details = ledger.saleDetails[disposal.id] else { continue }

            let cost = disposal.allowableCost
            sales.append(RealisedSaleResult(
                transactionID: disposal.id,
                executedAt: disposal.date,
                quantitySold: details.quantity,
                grossProceedsGBP: details.gross,
                sellingFeeGBP: details.fee,
                netProceedsGBP: disposal.proceeds,
                averageCostPerShareGBP: cost / details.quantity,
                costBasisDisposedGBP: cost,
                realisedGainLossGBP: disposal.gain,
                remainingQuantity: disposal.poolAfter.quantity,
                remainingCostBasisGBP: disposal.poolAfter.cost
            ))
            explanations[disposal.id] = explanation(
                for: disposal,
                recordedQuantity: details.quantity,
                transactionID: disposal.id
            )
        }

        return Section104StockHistory(
            sales: sales,
            explanations: explanations,
            endingPoolQuantity: output.pool.quantity,
            endingPoolCostBasisGBP: output.pool.cost
        )
    }

    /// What-if for the sell screen: how a sale of `quantity` shares right now would be
    /// matched and what gain it would give. Nothing is saved. Returns nil if the shares
    /// could not be covered by the ledger.
    func previewSale(
        for stock: Stock,
        quantity: Decimal,
        netProceedsGBP: Decimal,
        executedAt: Date = Date(),
        in context: NSManagedObjectContext
    ) throws -> Section104SaleExplanation? {
        guard let proposed = try disposals(
            for: stock,
            includingSaleOf: quantity,
            netProceedsGBP: netProceedsGBP,
            executedAt: executedAt,
            in: context
        ) else { return nil }

        return explanation(for: proposed.sale, recordedQuantity: quantity, transactionID: nil)
    }

    /// Every disposal of the stock as it would be matched with one extra, unsaved sale.
    /// Returns nil if the ledger could not cover that sale.
    func disposals(
        for stock: Stock,
        includingSaleOf quantity: Decimal,
        netProceedsGBP: Decimal,
        executedAt: Date,
        in context: NSManagedObjectContext
    ) throws -> (sale: Section104.DisposalResult, all: [Section104.DisposalResult])? {
        guard quantity > .zero else { return nil }

        let ledger = try gatherLedger(for: stock, in: context)
        let previewID = UUID()
        var entries = ledger.entries
        entries.append(Section104.Entry(
            id: previewID,
            date: executedAt,
            kind: .disposal,
            quantity: quantity,
            value: netProceedsGBP
        ))

        let output = Section104.calculate(
            Section104.normalised(entries, splits: ledger.splits)
        )
        guard let disposal = output.disposals.first(where: { $0.id == previewID }),
              disposal.unmatchedQuantity == .zero
        else { return nil }

        return (disposal, output.disposals)
    }

    private func explanation(
        for disposal: Section104.DisposalResult,
        recordedQuantity: Decimal,
        transactionID: UUID?
    ) -> Section104SaleExplanation {
        // Matches are in current share units. Scale back to the units that applied
        // on the sale date, so the lines add up to the quantity the user sold.
        let scale = disposal.quantity > .zero ? recordedQuantity / disposal.quantity : 1
        return Section104SaleExplanation(
            transactionID: transactionID,
            quantity: recordedQuantity,
            netProceedsGBP: disposal.proceeds,
            allowableCostGBP: disposal.allowableCost,
            gainGBP: disposal.gain,
            lines: disposal.matches.map {
                Section104SaleExplanation.Line(
                    rule: $0.rule,
                    quantity: $0.quantity * scale,
                    costGBP: $0.allowableCost
                )
            }
        )
    }

    private func gatherLedger(
        for stock: Stock,
        in context: NSManagedObjectContext
    ) throws -> Ledger {

        var entries: [Section104.Entry] = []

        // Opening balances. Same eligibility rules as RealisedGainLossService:
        // reviewed date, positive quantity, date present.
        let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
        holdingRequest.predicate = NSPredicate(format: "stock == %@", stock)
        var openingDateByPortfolio: [NSManagedObjectID: Date] = [:]
        for holding in try context.fetch(holdingRequest) {
            guard let portfolio = holding.portfolio,
                  holding.needsOpeningBalanceDateReview == false,
                  let openingDate = holding.openingBalanceDate,
                  let quantity = holding.openingBalanceQuantityDecimal,
                  quantity > .zero
            else { continue }

            openingDateByPortfolio[portfolio.objectID] = openingDate
            entries.append(Section104.Entry(
                id: holding.id ?? UUID(),
                date: openingDate,
                kind: .openingBalance,
                quantity: quantity,
                value: holding.openingBalanceCostBasisGBPDecimal ?? .zero
            ))
        }

        // Trades from every portfolio.
        let tradeRequest: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        tradeRequest.predicate = NSPredicate(
            format: "stock == %@ AND statusRawValue == %@",
            stock,
            TransactionStatus.completed.rawValue
        )

        var saleDetails: [UUID: SaleDetails] = [:]

        for transaction in try context.fetch(tradeRequest) {
            guard let id = transaction.id,
                  let executedAt = transaction.executedAt
            else {
                throw RealisedGainLossError.invalidTransaction(
                    transactionID: transaction.id ?? UUID()
                )
            }

            // Trades before a portfolio's reviewed opening balance are superseded by it.
            if let portfolioID = transaction.portfolio?.objectID,
               let openingDate = openingDateByPortfolio[portfolioID],
               executedAt < openingDate {
                continue
            }

            let quantity = (transaction.quantity ?? .zero).decimalValue
            let gross = (transaction.grossValueGBP ?? .zero).decimalValue
            let fee = (transaction.banditFeeGBP ?? .zero).decimalValue
            guard quantity > .zero,
                  gross > .zero,
                  fee >= .zero,
                  let rawType = transaction.tradeTypeRawValue,
                  let tradeType = TradeType(rawValue: rawType)
            else {
                throw RealisedGainLossError.invalidTransaction(transactionID: id)
            }

            switch tradeType {
            case .buy:
                entries.append(Section104.Entry(
                    id: id,
                    date: executedAt,
                    kind: .acquisition,
                    quantity: quantity,
                    value: gross + fee
                ))
            case .sell:
                let net = gross - fee
                guard net >= .zero else {
                    throw RealisedGainLossError.invalidTransaction(transactionID: id)
                }
                entries.append(Section104.Entry(
                    id: id,
                    date: executedAt,
                    kind: .disposal,
                    quantity: quantity,
                    value: net
                ))
                saleDetails[id] = SaleDetails(quantity: quantity, gross: gross, fee: fee)
            }
        }

        // Splits, stock-wide.
        let splitRequest: NSFetchRequest<StockSplitEvent> = StockSplitEvent.fetchRequest()
        splitRequest.predicate = NSPredicate(format: "stock == %@", stock)
        var splits: [Section104.Split] = []
        for event in try context.fetch(splitRequest) {
            let numerator = (event.numerator ?? .zero).decimalValue
            let denominator = (event.denominator ?? .zero).decimalValue
            guard numerator > .zero,
                  denominator > .zero,
                  let effectiveDate = event.effectiveDate
            else {
                throw RealisedGainLossError.invalidSplitRatio
            }
            splits.append(Section104.Split(
                date: effectiveDate,
                ratio: numerator / denominator
            ))
        }

        return Ledger(entries: entries, splits: splits, saleDetails: saleDetails)
    }
}

/// Finds which UK tax years need their capital-gain records rebuilt after a trade.
///
/// Under the 30-day rule a purchase can re-match a sale made up to 30 days EARLIER,
/// possibly in the previous tax year, and because the pool spans every portfolio the
/// affected sale may sit in a different portfolio from the trade.
struct Section104TaxYearResolver {

    /// One sale date per tax year containing a completed sale of `stock` (any portfolio)
    /// on or after `date` minus 30 days, oldest first. Pass each date as `taxYearDate`.
    ///
    /// There is deliberately no upper bound: a trade changes the pool, so every LATER
    /// sale's cost can change too, and the 30-day rule can re-match sales up to 30 days
    /// EARLIER.
    func saleDates(
        for stock: Stock,
        from date: Date,
        in context: NSManagedObjectContext
    ) throws -> [Date] {
        let windowStart = Calendar.london.date(byAdding: .day, value: -30, to: date) ?? date

        let request: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "stock == %@ AND statusRawValue == %@ AND tradeTypeRawValue == %@ AND executedAt >= %@",
            stock,
            TransactionStatus.completed.rawValue,
            TradeType.sell.rawValue,
            windowStart as NSDate
        )

        var earliestByTaxYear: [String: Date] = [:]
        for sale in try context.fetch(request) {
            guard let executedAt = sale.executedAt else { continue }
            let key = Section104.taxYearLabel(for: executedAt)
            if let existing = earliestByTaxYear[key], existing <= executedAt { continue }
            earliestByTaxYear[key] = executedAt
        }
        return earliestByTaxYear.values.sorted()
    }
}
