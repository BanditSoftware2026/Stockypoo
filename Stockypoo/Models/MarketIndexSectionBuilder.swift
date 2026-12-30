import Foundation

/// Groups benchmarks under catalogue headings: index sections first, then
/// commodity sections, each alphabetical with alphabetical rows.
struct MarketIndexSectionBuilder {
    static func sections<Item>(
        for items: [Item],
        market: (Item) -> String?,
        name: (Item) -> String
    ) -> [MarketIndexSection<Item>] {
        let grouped = Dictionary(grouping: items) { title(forStoredMarket: market($0)) }

        let sections = grouped.map { title, members in
            MarketIndexSection(
                title: title,
                isCommodity: members.contains { isCommodity(storedMarket: market($0)) },
                items: members.sorted {
                    name($0).localizedCaseInsensitiveCompare(name($1)) == .orderedAscending
                }
            )
        }

        return sections.sorted { lhs, rhs in
            if lhs.isCommodity != rhs.isCommodity { return !lhs.isCommodity }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    private static func title(forStoredMarket market: String?) -> String {
        guard let market else { return "Other Indices" }
        return MarketIndexCategory(storedMarket: market)?.sectionTitle ?? "\(market) Indices"
    }

    private static func isCommodity(storedMarket market: String?) -> Bool {
        market.flatMap(MarketIndexCategory.init(storedMarket:))?.isCommodity ?? false
    }
}
