import Foundation

public enum MeetMicLabel {
    // The accessible label describes the action, not the current state.
    public static func enabled(_ name: String) -> Bool? {
        let label = name.lowercased().replacingOccurrences(of: " ", with: "")
        for (prefix, enabled) in [
            ("マイクをオフにする", true), ("マイクをオンにする", false),
            ("turnoffmicrophone", true), ("turnonmicrophone", false),
        ] {
            guard label.hasPrefix(prefix) else { continue }
            let rest = label.dropFirst(prefix.count)
            if rest.isEmpty || rest.hasPrefix("(") || rest.hasPrefix("（") { return enabled }
        }
        return nil
    }
}
