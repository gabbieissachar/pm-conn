// An agent's working folder as a path of this Mac (multi-machine slice H3c). A remote agent's folder is a path on another computer that may also exist here (the same login name on both),
// so it is never opened and never looked at.
import Foundation

public extension Agent {
    /// The folder to open or probe on this Mac: nil for an agent that runs on another computer, and nil when Herdr reports no folder.
    func localFolder(onThisMac: Bool) -> String? { onThisMac && !cwd.isEmpty ? cwd : nil }
}
