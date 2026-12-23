// The stand-in's answer to `herdr session list --json`: every folder in the stand-in's socket directory is a session, running when its socket answers, in the field names
// Herdr 0.9.5 uses (`name`, `running`, `default`, `session_dir`, `socket_path`), with the unnamed default session in the list as the real one has it.
import Foundation
import ConnCore

extension FakeHerdrServer {
    public static func sessionListJSON(directory: String) -> Data {
        let fm = FileManager.default
        var rows: [[String: Any]] = [["name": "default", "default": true, "running": false, "session_dir": directory, "socket_path": "\(directory)/herdr.sock"]]
        let names = ((try? fm.contentsOfDirectory(atPath: directory)) ?? []).sorted()
        for name in names {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: "\(directory)/\(name)", isDirectory: &isDir), isDir.boolValue else { continue }
            let socket = "\(directory)/\(name)/herdr.sock"
            var running = false
            if let probe = UnixLineSocket(path: socket) { probe.close(); running = true }
            rows.append(["name": name, "default": false, "running": running, "session_dir": "\(directory)/\(name)", "socket_path": socket])
        }
        return (try? JSONSerialization.data(withJSONObject: ["sessions": rows], options: [.sortedKeys])) ?? Data()
    }
}
