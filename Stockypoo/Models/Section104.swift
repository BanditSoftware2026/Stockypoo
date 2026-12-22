//
//  Section104.swift
//  Stockypoo
//
//  Pure UK share-matching engine (no Core Data). Feeds Section104GainCalculator.
//
//  Matching order for a disposal (HMRC share identification rules):
//    1. Same-day rule      acquisitions on the same UK calendar day
//    2. 30-day rule        acquisitions in the 30 days AFTER the disposal, earliest first
//    3. Section 104 pool   everything else, at the pool's average cost
//
//  Conventions (these match RealisedGainLossService):
//    - Acquisition value = gross GBP + fee. Disposal value = gross GBP - fee.
//    - A split takes effect BEFORE trades on its effective date.
//    - Quantities are normalised to CURRENT share units, so a split changes quantity
//      but never cost.
//    - Opening balances join the pool on their opening date. They are not matchable
//      by the same-day or 30-day rules, because they represent shares acquired earlier.
//

import Foundation

enum Section104 {

    enum EntryKind {
        case acquisition
        case disposal
        case openingBalance
    }

    struct Entry {
        let id: UUID
        /// Full timestamp. Used for split ordering and for tie-breaking within a day.
        let date: Date
        let kind: EntryKind
        /// Shares, in the units recorded at the time (before `normalised`).
        let quantity: Decimal
        /// GBP. Acquisition/opening: total cost. Disposal: net proceeds.
        let value: Decimal
    }

    /// ratio = new shares per old share (numerator / denominator). 4-for-1 = 4.
    struct Split {
        let date: Date
        let ratio: Decimal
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
        /// The acquisition matched by the same-day or 30-day rule. nil for pool matches.
        let acquisitionID: UUID?
    }

    struct PoolState: Equatable {
        var quantity: Decimal = 0
        var cost: Decimal = 0
    }

    struct DisposalResult {
        let id: UUID
        let date: Date
        /// Current share units.
        let quantity: Decimal
        let proceeds: Decimal
        let matches: [Match]
        /// Shares that no match or pool holding could cover. Non-zero means inconsistent data.
        let unmatchedQuantity: Decimal
        /// Pool state straight after this disposal (current share units).
        let poolAfter: PoolState

        var allowableCost: Decimal { matches.reduce(Decimal.zero) { $0 + $1.allowableCost } }
        var gain: Decimal { proceeds - allowableCost }
    }

    struct Output {
        let disposals: [DisposalResult]
        let pool: PoolState
    }

    // MARK: - Splits

    /// Multiplies each entry's quantity by every split that happens strictly AFTER it,
    /// so all quantities are in current share units. An entry at or after a split's
    /// effective date is already in post-split units.
    static func normalised(_ entries: [Entry], splits: [Split]) -> [Entry] {
        entries.map { entry in
            let factor = splits
                .filter { $0.date > entry.date }
                .reduce(Decimal(1)) { $0 * $1.ratio }
            return Entry(
                id: entry.id,
                date: entry.date,
                kind: entry.kind,
                quantity: entry.quantity * factor,
                value: entry.value
            )
        }
    }

    // MARK: - Matching

    private struct Lot {
        let entry: Entry
        let day: Date
        var remaining: Decimal
        var unitCost: Decimal { entry.value / entry.quantity }
    }

    private struct Sale {
        let entry: Entry
        let day: Date
        var remaining: Decimal
        var matches: [Match] = []
        var poolAfter = PoolState()
    }

    private enum Step {
        case opening(Int)
        case buy(Int)
        case sell(Int)
    }

    /// Entries must already be normalised (see `normalised`).
    static func calculate(_ entries: [Entry], calendar: Calendar = .london) -> Output {
        let ordered = entries
            .filter { $0.quantity > 0 }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }

        let openings = ordered.filter { $0.kind == .openingBalance }
        var lots = ordered
            .filter { $0.kind == .acquisition }
            .map { Lot(entry: $0, day: calendar.startOfDay(for: $0.date), remaining: $0.quantity) }
        var sales = ordered
            .filter { $0.kind == .disposal }
            .map { Sale(entry: $0, day: calendar.startOfDay(for: $0.date), remaining: $0.quantity) }

        func match(sale s: Int, lot l: Int, rule: MatchRule) {
            let quantity = min(sales[s].remaining, lots[l].remaining)
            guard quantity > 0 else { return }
            sales[s].remaining -= quantity
            lots[l].remaining -= quantity
            sales[s].matches.append(Match(
                rule: rule,
                quantity: quantity,
                allowableCost: lots[l].unitCost * quantity,
                acquisitionID: lots[l].entry.id
            ))
        }

        // 1. Same-day rule, for ALL sales first, so one sale's 30-day match
        //    can never take shares another sale needs for same-day matching.
        for s in sales.indices {
            for l in lots.indices where lots[l].day == sales[s].day {
                match(sale: s, lot: l, rule: .sameDay)
            }
        }

        // 2. 30-day rule: acquisitions in the 30 days after the disposal.
        for s in sales.indices {
            guard let windowEnd = calendar.date(byAdding: .day, value: 30, to: sales[s].day) else {
                continue
            }
            for l in lots.indices where lots[l].day > sales[s].day && lots[l].day <= windowEnd {
                match(sale: s, lot: l, rule: .thirtyDay)
            }
        }

        // 3. Section 104 pool, in date order. Within a day: opening balances,
        //    then acquisitions, then disposals.
        var steps: [(day: Date, order: Int, date: Date, step: Step)] = []
        for o in openings.indices {
            steps.append((calendar.startOfDay(for: openings[o].date), 0, openings[o].date, .opening(o)))
        }
        for l in lots.indices where lots[l].remaining > 0 {
            steps.append((lots[l].day, 1, lots[l].entry.date, .buy(l)))
        }
        for s in sales.indices {
            steps.append((sales[s].day, 2, sales[s].entry.date, .sell(s)))
        }
        steps.sort { ($0.day, $0.order, $0.date) < ($1.day, $1.order, $1.date) }

        var pool = PoolState()
        for item in steps {
            switch item.step {
            case .opening(let o):
                pool.quantity += openings[o].quantity
                pool.cost += openings[o].value

            case .buy(let l):
                pool.quantity += lots[l].remaining
                pool.cost += lots[l].unitCost * lots[l].remaining

            case .sell(let s):
                let take = min(sales[s].remaining, pool.quantity)
                if take > 0 {
                    // Emptying the pool takes all remaining cost, leaving no rounding residue.
                    let cost = take == pool.quantity ? pool.cost : pool.cost * take / pool.quantity
                    pool.quantity -= take
                    pool.cost -= cost
                    sales[s].remaining -= take
                    sales[s].matches.append(Match(
                        rule: .pool,
                        quantity: take,
                        allowableCost: cost,
                        acquisitionID: nil
                    ))
                }
                sales[s].poolAfter = pool
            }
        }

        let disposals = sales.map { sale in
            DisposalResult(
                id: sale.entry.id,
                date: sale.entry.date,
                quantity: sale.entry.quantity,
                proceeds: sale.entry.value,
                matches: sale.matches,
                unmatchedQuantity: sale.remaining,
                poolAfter: sale.poolAfter
            )
        }
        return Output(disposals: disposals, pool: pool)
    }

    // MARK: - UK tax year

    /// UK tax year runs 6 April to 5 April, e.g. "2026/27". Same rule as
    /// RealisedGainLossProcessingService.
    static func taxYearLabel(for date: Date, calendar: Calendar = .london) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        let startYear = (month > 4 || (month == 4 && day >= 6)) ? year : year - 1
        return String(format: "%d/%02d", startYear, (startYear + 1) % 100)
    }
}

/// Extra capital gains tax a proposed sale would cause, given the year's gains so far.
/// Pure arithmetic with the same exemption and rate treatment as the recorded sale.
struct SaleTaxEstimate: Equatable {
    let yearGainBeforeGBP: Decimal
    let yearGainAfterGBP: Decimal
    let annualExemptionGBP: Decimal
    let taxRate: Decimal

    /// Negative when the sale would give back tax already deducted.
    var estimatedTaxGBP: Decimal {
        liability(on: yearGainAfterGBP) - liability(on: yearGainBeforeGBP)
    }

    private func liability(on gain: Decimal) -> Decimal {
        max(.zero, gain - annualExemptionGBP) * taxRate
    }
}

extension Calendar {
    /// Gregorian calendar in Europe/London, the day boundary HMRC matching rules use.
    static var london: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        return calendar
    }
}
