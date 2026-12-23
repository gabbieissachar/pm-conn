// The tooltips of the reader's links to another conversation and to the reply that asked a key, in the web page's words (`refLink` and
// `linkKeyRefs` in `template.html`). Mac only shows them: a touch screen has no pointer to hold over a link. Foundation only: macOS and iOS.
import Foundation

public enum LinkTips {
    /// `name`: the conversation's pane label, or the first 8 characters of its id when it has none.
    public static func session(_ name: String) -> String { "Open \(name) in the reader" }
    public static func key(_ key: String) -> String { "Open the reply that asked \(key)" }
}
