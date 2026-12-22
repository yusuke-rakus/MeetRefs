import Foundation
import Observation

@MainActor @Observable
public final class MeetingPreferences {
    public enum ProjectRowID: Hashable, Codable {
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

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        browserBundleID = defaults.string(forKey: "PreferredBrowserBundleID")
        projectID = defaults.string(forKey: "PreferredProjectID") ?? ""
        collapsed = defaults.data(forKey: "CollapsedProjects").flatMap {
            try? JSONDecoder().decode(Set<ProjectRowID>.self, from: $0)
        } ?? []
    }

    public func setExpanded(_ expanded: Bool, for row: ProjectRowID) {
        if expanded { collapsed.remove(row) } else { collapsed.insert(row) }
        defaults.set(try? JSONEncoder().encode(collapsed), forKey: "CollapsedProjects")
    }
}
