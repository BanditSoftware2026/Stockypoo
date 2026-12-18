//
//  Section104.swift
//  Stockypoo
//
//  Created by graeme carmichael on 18/12/2026.
//
//
//  Section104.swift
//  Stockypoo
//
//  UK share matching for Capital Gains Tax:
//    1. Same-day rule
//    2. 30-day ("bed and breakfast") rule
//    3. Section 104 pool (average cost)
//
//  Layout:
//    - Section104                      pure value-type engine, no Core Data, unit-testable
//    - Core Data entities              Section104Pool / Section104Disposal / Section104Match
//    - Section104InputProviding        the ONLY place that knows your Transaction/Split shape
//    - Section104Service               rebuilds a stock's pool + disposals, like the sync services
//
//  Design choices:
//    - Results are DERIVED data. Every recalculation deletes and rebuilds a stock's
//      disposals, so editing an old trade, adding a manual split or fixing a provider
//      split can never leave stale matches behind.
//    - Only taxable "general" accounts feed the engine. ISA / SIPP trades are skipped
//      in the input provider.
//    - All money is GBP and Decimal. Convert foreign currency at the trade date.
//    - Quantities are normalised to CURRENT share units (splits applied retroactively).
//      Cost is unaffected by a split, only quantity.
//
//  ---------------------------------------------------------------------------
//  Core Data model additions (add to your .xcdatamodeld)
//  ---------------------------------------------------------------------------
//  Section104Pool       (Class: Section104Pool, Codegen: Manual/None)
//      quantity         Decimal, default 0
//      allowableCost    Decimal, default 0
//      updatedAt        Date
//      stock            to-one  Stock               inverse: section104Pool, Nullify
//      disposals        to-many Section104Disposal   inverse: pool, Cascade
//      Constraint: stock (unique)
//
//  Section104Disposal   (Class: Section104Disposal)
//      transactionID    UUID
//      date             Date
//      taxYear          String        e.g. "2026/27"   (index this)
//      quantity         Decimal
//      proceeds         Decimal
//      allowableCost    Decimal
//      gain             Decimal
//      unmatchedQuantity Decimal      > 0 means trades are missing (see warnings)
//      pool             to-one  Section104Pool       inverse: disposals, Nullify
//      matches          to-many Section104Match      inverse: disposal, Cascade
//
//  Section104Match      (Class: Section104Match)
//      rule             Int16         0 same-day, 1 thirty-day, 2 pool
//      quantity         Decimal
//      allowableCost    Decimal
//      acquisitionTransactionID UUID? optional (nil for pool matches)
//      disposal         to-one  Section104Disposal   inverse: matches, Nullify
//
//  On Stock add:  section104Pool  to-one Section104Pool, inverse: stock, Cascade
//                 and in the class:  @NSManaged var section104Pool: Section104Pool?
//

import Foundation
import CoreData

// MARK: - Pure engine


#if false
enum Section104 {

    enum TradeKind { case acquisition, disposal }

    struct Trade {
        let id: UUID
        let date: Date
        let kind: TradeKind
        /// Shares, in the units recorded at the time of the trade (pre-normalisation).
        let quantity: Decimal
        /// GBP. Acquisition: cost including fees. Disposal: proceeds net of fees.
        let value: Decimal
    }

    /// ratio = new shares per old share. 2-for-1 split = 2, 1-for-10 consolidation = 0.1.
    struct Split {
        let date: Date   // ex-date
        let ratio: Decimal
    }

    struct Inputs {
        var trades: [Trade]
        var splits: [Split]
    }

    enum MatchRule: Int16 {
        case sameDay = 0
        case thirtyDay = 1
        case pool = 2
    }

    struct Match {
        let rule: MatchRule
        let quantity: Decimal
        let allowableCost: Decimal
        let acquisitionID: UUID?
    }

    struct DisposalResult {
        let id: UUID
        let date: Date
        let quantity: Decimal
        let proceeds: Decimal
        let matches: [Match]
        /// Shares sold that no acquisition or pool holding could cover. Almost always
        /// means missing buys (transfers in, pre-start-date holdings, bad split data).
        let unmatchedQuantity: Decimal

        var allowableCost: Decimal { matches.reduce(0) { $0 + $1.allowableCost } }
        /// Overstated if unmatchedQuantity > 0, because unmatched shares have no cost.
        var gain: Decimal { proceeds - allowableCost }
    }

    struct PoolState {
        var quantity: Decimal = 0
        var cost: Decimal = 0
    }

    struct Output {
        let disposals: [DisposalResult]
        let pool: PoolState
    }

    // MARK: Splits

    /// Multiplies each trade's quantity by every split that happens AFTER the trade date,
    /// so everything is expressed in current share units. A trade on the ex-date is
    /// assumed to already be in post-split units.
    /// If you store broker quantities that are already split-adjusted, skip this step.
    static func normalised(_ trades: [Trade],
                           splits: [Split],
                           calendar: Calendar = .london) -> [Trade] {
        trades.map { trade in
            let day = calendar.startOfDay(for: trade.date)
            let factor = splits
                .filter { calendar.startOfDay(for: $0.date) > day }
                .reduce(Decimal(1)) { $0 * $1.ratio }
            return Trade(id: trade.id,
                         date: day,
                         kind: trade.kind,
                         quantity: trade.quantity * factor,
                         value: trade.value)
        }
    }

    // MARK: Matching

    private struct Lot {
        let trade: Trade
        var remaining: Decimal
        var unitCost: Decimal { trade.value / trade.quantity }
    }

    private struct Sale {
        let trade: Trade
        var remaining: Decimal
        var matches: [Match] = []
    }

    /// Trades must already be normalised (see `normalised`) and use start-of-day dates.
    static func calculate(_ trades: [Trade], calendar: Calendar = .london) -> Output {
        let ordered = trades
            .filter { $0.quantity > 0 }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }

        var lots = ordered
            .filter { $0.kind == .acquisition }
            .map { Lot(trade: $0, remaining: $0.quantity) }
        var sales = ordered
            .filter { $0.kind == .disposal }
            .map { Sale(trade: $0, remaining: $0.quantity) }

        func match(sale s: Int, lot l: Int, rule: MatchRule) {
            let q = min(sales[s].remaining, lots[l].remaining)
            guard q > 0 else { return }
            sales[s].remaining -= q
            lots[l].remaining -= q
            sales[s].matches.append(Match(rule: rule,
                                          quantity: q,
                                          allowableCost: lots[l].unitCost * q,
                                          acquisitionID: lots[l].trade.id))
        }

        // 1. Same-day rule. Done for ALL sales before any 30-day matching, so an earlier
        //    sale's 30-day match can't steal shares a later sale needs for same-day.
        for s in sales.indices {
            for l in lots.indices where lots[l].trade.date == sales[s].trade.date {
                match(sale: s, lot: l, rule: .sameDay)
            }
        }

        // 2. 30-day rule: acquisitions in the 30 days AFTER the sale, earliest first.
        for s in sales.indices {
            let start = sales[s].trade.date
            guard let end = calendar.date(byAdding: .day, value: 30, to: start) else { continue }
            for l in lots.indices where lots[l].trade.date > start && lots[l].trade.date <= end {
                match(sale: s, lot: l, rule: .thirtyDay)
            }
        }

        // 3. Section 104 pool: leftover acquisitions go in, leftover disposals come out
        //    at average cost, in date order.
        enum Step { case buy(Int), sell(Int) }
        var steps: [(date: Date, order: Int, step: Step)] = []
        for l in lots.indices where lots[l].remaining > 0 {
            steps.append((lots[l].trade.date, 0, .buy(l)))
        }
        for s in sales.indices where sales[s].remaining > 0 {
            steps.append((sales[s].trade.date, 1, .sell(s)))
        }
        steps.sort { ($0.date, $0.order) < ($1.date, $1.order) }

        var pool = PoolState()
        for entry in steps {
            switch entry.step {
            case .buy(let l):
                pool.quantity += lots[l].remaining
                pool.cost += lots[l].unitCost * lots[l].remaining

            case .sell(let s):
                let take = min(sales[s].remaining, pool.quantity)
                guard take > 0 else { continue }
                // Take everything when emptying the pool so no rounding residue is left.
                let cost = take == pool.quantity ? pool.cost : pool.cost * take / pool.quantity
                pool.quantity -= take
                pool.cost -= cost
                sales[s].remaining -= take
                sales[s].matches.append(Match(rule: .pool,
                                              quantity: take,
                                              allowableCost: cost,
                                              acquisitionID: nil))
            }
        }

        let results = sales.map {
            DisposalResult(id: $0.trade.id,
                           date: $0.trade.date,
                           quantity: $0.trade.quantity,
                           proceeds: $0.trade.value,
                           matches: $0.matches,
                           unmatchedQuantity: $0.remaining)
        }
        return Output(disposals: results, pool: pool)
    }

    // MARK: UK tax year

    /// UK tax year runs 6 April to 5 April. Returns e.g. "2026/27".
    static func taxYearLabel(for date: Date, calendar: Calendar = .london) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let year = c.year ?? 0, month = c.month ?? 1, day = c.day ?? 1
        let start = (month > 4 || (month == 4 && day >= 6)) ? year : year - 1
        return String(format: "%d/%02d", start, (start + 1) % 100)
    }
}

extension Calendar {
    static var london: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        return calendar
    }
}

extension Decimal {
    func rounded(scale: Int = 2) -> Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, scale, .plain)
        return result
    }
}

// MARK: - Core Data entities

@objc(Section104Pool)
final class Section104Pool: NSManagedObject {
    @NSManaged var quantity: NSDecimalNumber
    @NSManaged var allowableCost: NSDecimalNumber
    @NSManaged var updatedAt: Date
    @NSManaged var stock: Stock
    @NSManaged var disposals: Set<Section104Disposal>
}

@objc(Section104Disposal)
final class Section104Disposal: NSManagedObject {
    @NSManaged var transactionID: UUID
    @NSManaged var date: Date
    @NSManaged var taxYear: String
    @NSManaged var quantity: NSDecimalNumber
    @NSManaged var proceeds: NSDecimalNumber
    @NSManaged var allowableCost: NSDecimalNumber
    @NSManaged var gain: NSDecimalNumber
    @NSManaged var unmatchedQuantity: NSDecimalNumber
    @NSManaged var pool: Section104Pool
    @NSManaged var matches: Set<Section104Match>
}

@objc(Section104Match)
final class Section104Match: NSManagedObject {
    @NSManaged var rule: Int16
    @NSManaged var quantity: NSDecimalNumber
    @NSManaged var allowableCost: NSDecimalNumber
    @NSManaged var acquisitionTransactionID: UUID?
    @NSManaged var disposal: Section104Disposal
}

// MARK: - Input adapter (the only part that knows your existing model)

protocol Section104InputProviding {
    /// Taxable-account trades (GBP) and split history for one stock.
    func inputs(for stock: Stock, in context: NSManagedObjectContext) throws -> Section104.Inputs
}

/// ASSUMPTIONS, adjust the keys below to match your model:
///   StockTransaction: id UUID, date Date, isBuy Bool, quantity Decimal, pricePerShare Decimal,
///                     fees Decimal, currencyCode String, accountType String ("general"/"isa"/"sipp")
///   StockSplit:       exDate Date, ratio Decimal (new shares per old share)
///   Stock:            transactions (to-many), splits (to-many)
///
/// If prices for UK stocks are stored in pence (GBX), divide by 100 here before converting.
struct CoreDataSection104InputProvider: Section104InputProviding {

    /// GBP value of `amount` in `currencyCode` on `date`.
    /// Wire this to your ExchangeRateLookupService (return `amount` unchanged for GBP).
    let toGBP: (_ amount: Decimal, _ currencyCode: String, _ date: Date) throws -> Decimal

    private enum Key {
        static let transactions = "transactions"
        static let splits = "splits"
        static let id = "id", date = "date", isBuy = "isBuy"
        static let quantity = "quantity", price = "pricePerShare", fees = "fees"
        static let currency = "currencyCode", account = "accountType"
        static let exDate = "exDate", ratio = "ratio"
    }

    func inputs(for stock: Stock, in context: NSManagedObjectContext) throws -> Section104.Inputs {
        let rawTransactions = (stock.value(forKey: Key.transactions) as? Set<NSManagedObject>) ?? []
        let rawSplits = (stock.value(forKey: Key.splits) as? Set<NSManagedObject>) ?? []

        var trades: [Section104.Trade] = []
        for tx in rawTransactions {
            // ISA / SIPP trades are outside CGT, so they never enter the pool.
            guard (tx.value(forKey: Key.account) as? String) == "general" else { continue }
            guard let id = tx.value(forKey: Key.id) as? UUID,
                  let date = tx.value(forKey: Key.date) as? Date,
                  let isBuy = tx.value(forKey: Key.isBuy) as? Bool,
                  let quantity = (tx.value(forKey: Key.quantity) as? NSDecimalNumber)?.decimalValue,
                  let price = (tx.value(forKey: Key.price) as? NSDecimalNumber)?.decimalValue
            else { continue }

            let fees = (tx.value(forKey: Key.fees) as? NSDecimalNumber)?.decimalValue ?? 0
            let currency = (tx.value(forKey: Key.currency) as? String) ?? "GBP"

            let gross = quantity * price
            let net = isBuy ? gross + fees : gross - fees   // cost incl. fees / proceeds net of fees
            let gbp = try toGBP(net, currency, date)

            trades.append(.init(id: id,
                                date: date,
                                kind: isBuy ? .acquisition : .disposal,
                                quantity: quantity,
                                value: gbp))
        }

        let splits: [Section104.Split] = rawSplits.compactMap { split in
            guard let date = split.value(forKey: Key.exDate) as? Date,
                  let ratio = (split.value(forKey: Key.ratio) as? NSDecimalNumber)?.decimalValue,
                  ratio > 0 else { return nil }
            return .init(date: date, ratio: ratio)
        }

        return .init(trades: trades, splits: splits)
    }
}

// MARK: - Service

/// Rebuilds a stock's Section 104 pool and disposal matches from its trades and splits.
///
/// Call it after anything that can change the answer:
///   - a transaction is added, edited or deleted
///   - a stock split is synced or entered manually
///   - FX rates for the trade dates are backfilled
///
/// Same shape as the catalogue sync services: one fresh background context per stock,
/// failures isolated per stock so one bad stock doesn't stop the rest.
final class Section104Service: @unchecked Sendable {

    struct StockFailure: Error {
        let stockID: NSManagedObjectID
        let underlying: Error
    }

    private let container: NSPersistentContainer
    private let inputs: Section104InputProviding

    init(container: NSPersistentContainer, inputs: Section104InputProviding) {
        self.container = container
        self.inputs = inputs
    }

    func recalculate(stockID: NSManagedObjectID) async throws {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.name = "Section104Service"

        try await context.perform {
            guard let stock = try context.existingObject(with: stockID) as? Stock else { return }
            let input = try self.inputs.inputs(for: stock, in: context)
            let trades = Section104.normalised(input.trades, splits: input.splits)
            let output = Section104.calculate(trades)
            try self.store(output, for: stock, in: context)
        }
    }

    /// Recalculates every active stock. Returns the failures rather than throwing,
    /// so the caller can surface them the way the sync runner surfaces provider errors.
    func recalculateAllActiveStocks() async -> [StockFailure] {
        let ids: [NSManagedObjectID]
        do {
            let context = container.newBackgroundContext()
            ids = try await context.perform {
                let request = NSFetchRequest<NSManagedObjectID>(entityName: "Stock")
                request.resultType = .managedObjectIDResultType
                request.predicate = NSPredicate(format: "isActive == YES")   // adjust to your flag
                return try context.fetch(request)
            }
        } catch {
            return []
        }

        var failures: [StockFailure] = []
        for id in ids {
            do { try await recalculate(stockID: id) }
            catch { failures.append(StockFailure(stockID: id, underlying: error)) }
        }
        return failures
    }

    // MARK: Persistence

    private func store(_ output: Section104.Output,
                       for stock: Stock,
                       in context: NSManagedObjectContext) throws {
        let pool = stock.section104Pool ?? Section104Pool(context: context)
        pool.stock = stock
        pool.quantity = NSDecimalNumber(decimal: output.pool.quantity)
        pool.allowableCost = NSDecimalNumber(decimal: output.pool.cost.rounded())
        pool.updatedAt = Date()

        // Derived data: wipe and rebuild (matches cascade with their disposal).
        for old in pool.disposals { context.delete(old) }

        for result in output.disposals {
            let disposal = Section104Disposal(context: context)
            disposal.pool = pool
            disposal.transactionID = result.id
            disposal.date = result.date
            disposal.taxYear = Section104.taxYearLabel(for: result.date)
            disposal.quantity = NSDecimalNumber(decimal: result.quantity)
            disposal.proceeds = NSDecimalNumber(decimal: result.proceeds.rounded())
            disposal.allowableCost = NSDecimalNumber(decimal: result.allowableCost.rounded())
            disposal.gain = NSDecimalNumber(decimal: result.gain.rounded())
            disposal.unmatchedQuantity = NSDecimalNumber(decimal: result.unmatchedQuantity)

            for m in result.matches {
                let match = Section104Match(context: context)
                match.disposal = disposal
                match.rule = m.rule.rawValue
                match.quantity = NSDecimalNumber(decimal: m.quantity)
                match.allowableCost = NSDecimalNumber(decimal: m.allowableCost.rounded())
                match.acquisitionTransactionID = m.acquisitionID
            }
        }

        if context.hasChanges { try context.save() }
    }
}

// MARK: - Reporting helpers

extension Section104Service {

    /// Net realised gain for a tax year label such as "2026/27".
    /// Compare against the annual exempt amount in your own settings, since it changes by year.
    static func netRealisedGain(taxYear: String,
                                in context: NSManagedObjectContext) throws -> Decimal {
        let request = NSFetchRequest<Section104Disposal>(entityName: "Section104Disposal")
        request.predicate = NSPredicate(format: "taxYear == %@", taxYear)
        return try context.fetch(request).reduce(Decimal(0)) { $0 + $1.gain.decimalValue }
    }

    /// Disposals with unmatched shares, i.e. trades the pool couldn't cover.
    /// Show these as a warning, because the gain on them is overstated until the missing buys are added.
    static func disposalsNeedingAttention(in context: NSManagedObjectContext) throws -> [Section104Disposal] {
        let request = NSFetchRequest<Section104Disposal>(entityName: "Section104Disposal")
        request.predicate = NSPredicate(format: "unmatchedQuantity > 0")
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: true)]
        return try context.fetch(request)
    }
}

// MARK: - Worked example (for a unit test)
//
//   1 Jun  buy  1000 @ £4.00 = £4,000
//   1 Jul  buy   500 @ £5.00 = £2,500        pool: 1,500 shares, cost £6,500
//   1 Aug  sell  600 for £3,600
//     -> pool cost removed = 6,500 × 600 / 1,500 = £2,600, gain = £1,000
//        pool left: 900 shares, cost £3,900
//
//   Add a buy of 200 @ £6.00 = £1,200 on 10 Aug (within 30 days of the 1 Aug sale):
//     -> 200 of the sale matches that buy (30-day rule, cost £1,200)
//        remaining 400 come from the pool at the average cost of 6,500 / 1,500
//        gain = 3,600 − (1,200 + 1,733.33) = £666.67


#endif
