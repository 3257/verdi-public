import Foundation

/// Appends a later page of results to the rows already on screen.
///
/// Transports disagree about paging: the REST API offsets by page, while the gh CLI has no
/// offset and is asked for a larger bound that overlaps the earlier pages. Both therefore return
/// items the caller may already hold. Merging keeps the existing order and the first occurrence
/// of each identity, so a PR that appears in two pages is shown once and no visible row is
/// dropped or reordered.
enum PRResultPager {
    static func merge(existing: [WorkItem], incoming: [WorkItem]) -> [WorkItem] {
        var seen = Set(existing.map(\.selectionIdentity))
        var merged = existing
        merged.reserveCapacity(existing.count + incoming.count)
        for item in incoming where seen.insert(item.selectionIdentity).inserted {
            merged.append(item)
        }
        return merged
    }
}
