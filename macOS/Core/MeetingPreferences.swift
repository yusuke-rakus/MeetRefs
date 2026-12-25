import Foundation
import Observation

@MainActor @Observable
public final class MeetingPreferences {
    public enum ProjectRowID: Hashable, Codable, Sendable {
        case project(String)
        case history(String)
    }

    private let defaults: UserDefaults
    public var browserBundleID: String? {
        didSet { defaults.set(browserBundleID, forKey: "PreferredBrowserBundleID") }
    }
    public var projectID: String {
        didSet { defaults.set(projectID, forKey: "PreferredProjectID") }
    }
    public private(set) var collapsed: Set<ProjectRowID>

    private var projectOrder: [ProjectRowID]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        browserBundleID = defaults.string(forKey: "PreferredBrowserBundleID")
        projectID = defaults.string(forKey: "PreferredProjectID") ?? ""
        projectOrder = defaults.data(forKey: "SidebarProjectOrder").flatMap {
            try? JSONDecoder().decode([ProjectRowID].self, from: $0)
        } ?? []
        collapsed = defaults.data(forKey: "CollapsedProjects").flatMap {
            try? JSONDecoder().decode(Set<ProjectRowID>.self, from: $0)
        } ?? []
    }

    public func orderedProjects(_ rows: [ProjectRowID]) -> [ProjectRowID] {
        var remaining = Set(rows)
        let known = projectOrder.filter { remaining.remove($0) != nil }
        return known + rows.filter { remaining.contains($0) }
    }

    public func moveProject(_ source: ProjectRowID, toInsertionIndex index: Int, in rows: [ProjectRowID]) {
        guard (0...rows.count).contains(index), let from = rows.firstIndex(of: source) else { return }
        // Removing the source shifts every insertion point below it up by one.
        moveProject(source, to: rows[index > from ? index - 1 : index], in: rows)
    }

    public func moveProject(_ source: ProjectRowID, to target: ProjectRowID, in rows: [ProjectRowID]) {
        guard source != target, let from = rows.firstIndex(of: source),
              let to = rows.firstIndex(of: target) else { return }
        var moved = rows
        moved.remove(at: from)
        moved.insert(source, at: to)
        // Keep the positions of temporarily unavailable projects.
        let visible = Set(rows)
        var iterator = moved.makeIterator()
        projectOrder = projectOrder.map { visible.contains($0) ? iterator.next() ?? $0 : $0 }
        projectOrder.append(contentsOf: iterator)
        defaults.set(try? JSONEncoder().encode(projectOrder), forKey: "SidebarProjectOrder")
    }

    public func setExpanded(_ expanded: Bool, for row: ProjectRowID) {
        if expanded { collapsed.remove(row) } else { collapsed.insert(row) }
        defaults.set(try? JSONEncoder().encode(collapsed), forKey: "CollapsedProjects")
    }
}
