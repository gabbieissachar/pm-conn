// The page half of dictation: where the script lives, the one message handler it talks to, and how Conn calls it back. The handler takes only the page's own top
// frame, from the address Conn loaded (the same rule as the reply panel's hand-off), and only the messages `DictationPageMessage` lists.
import WebKit
import ConnCore
import ConnDictation

enum DictationPage {
    static let handlerName = "connDictation"
    /// A content world of its own: the page's scripts cannot see the script's variables or post to its handler; the script still reads the page's DOM, and the events it fires reach the page.
    static let world = WKContentWorld.world(name: "conn-dictation")

    /// The script, read once from the app bundle (`build.sh` installs `Resources/dictation/page.js`). nil when the bundle has none: the page then has no mic.
    static let script: String? = {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("dictation/page.js"), let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }()
}

final class DictationProxy: NSObject, WKScriptMessageHandler {
    weak var box: WebBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let parsed = DictationPageMessage.decode(message.body) else { return }
        let origin = message.frameInfo.securityOrigin
        let host = origin.host, scheme = origin.protocol.lowercased()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let box = self?.box, ReplyPanelOrigin.allows(scheme: scheme, host: host, pageBase: box.baseURL) else { return }
                box.dictation?.handle(parsed, from: box)
            }
        }
    }
}
