import Foundation
import Observation
import SwiftUI

/// The window chrome a person arranges while browsing: the split-view visibility, the query-panel
/// collapse, and the PR list's own search and repository filters.
///
/// This is persisted on its own instead of with `@SceneStorage`. Scene storage only survives when
/// macOS restores the scene, which depends on the user's "Close windows when quitting" preference
/// and is switched off in the offline fixture; earlier builds therefore lost the sidebar
/// visibility, the collapsed query panel and the list filters on an ordinary relaunch even though
/// the workspace promise says they return. Writing at the moment of change makes the restore
/// deterministic and independent of system scene restoration.
struct WindowState: Codable, Equatable {
    /// `NavigationSplitViewVisibility` by name: all, doubleColumn, detailOnly or automatic.
    var columnVisibility: String = "all"
    var queryControlsCollapsed: Bool = false
    /// PR-list search text, keyed by the owning panel's filter scope.
    var prSearchText: [String: String] = [:]
    /// PR-list repository filter, keyed by the owning panel's filter scope.
    var prRepositoryFilter: [String: String] = [:]
}

/// Persists the arranged window chrome independently from macOS scene restoration.
@MainActor
@Observable
final class WindowStateStore {
    static let shared = WindowStateStore()

    private static let key = "browsing.window.v1"
    private let defaults: UserDefaults

    private(set) var state: WindowState

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.state = WindowStateStore.load(from: defaults)
    }

    private static func load(from defaults: UserDefaults) -> WindowState {
        guard let data = defaults.data(forKey: key),
              let state = try? JSONDecoder().decode(WindowState.self, from: data) else {
            return WindowState()
        }
        return state
    }

    // MARK: - Split-view visibility

    var columnVisibility: NavigationSplitViewVisibility {
        WindowStateStore.visibility(named: state.columnVisibility)
    }

    func setColumnVisibility(_ value: NavigationSplitViewVisibility) {
        state.columnVisibility = WindowStateStore.name(for: value)
        persist()
    }

    var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(get: { self.columnVisibility }, set: { self.setColumnVisibility($0) })
    }

    static func visibility(named name: String) -> NavigationSplitViewVisibility {
        switch name {
        case "doubleColumn": .doubleColumn
        case "detailOnly": .detailOnly
        case "automatic": .automatic
        default: .all
        }
    }

    static func name(for value: NavigationSplitViewVisibility) -> String {
        switch value {
        case .all: "all"
        case .doubleColumn: "doubleColumn"
        case .detailOnly: "detailOnly"
        case .automatic: "automatic"
        default: "all"
        }
    }

    // MARK: - Query panel

    var queryControlsCollapsed: Bool { state.queryControlsCollapsed }

    func setQueryControlsCollapsed(_ value: Bool) {
        state.queryControlsCollapsed = value
        persist()
    }

    // MARK: - PR list filters

    func searchText(scope: String) -> String { state.prSearchText[scope] ?? "" }

    func setSearchText(_ value: String, scope: String) {
        state.prSearchText[scope] = value
        persist()
    }

    func searchTextBinding(scope: String) -> Binding<String> {
        Binding(get: { self.searchText(scope: scope) }, set: { self.setSearchText($0, scope: scope) })
    }

    func repositoryFilter(scope: String) -> String { state.prRepositoryFilter[scope] ?? "" }

    func setRepositoryFilter(_ value: String, scope: String) {
        state.prRepositoryFilter[scope] = value
        persist()
    }

    func repositoryFilterBinding(scope: String) -> Binding<String> {
        Binding(
            get: { self.repositoryFilter(scope: scope) },
            set: { self.setRepositoryFilter($0, scope: scope) }
        )
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
