// The Herdr client view when the selected agent runs on another machine (multi-machine slice H4; README "Herdr client mode").
import SwiftUI
import ConnCore
import ConnTerminal

/// The Herdr client view: the client of the selected agent's machine.
struct HerdrClientArea: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        let machine = app.clientViewMachine
        // One view per machine, so a switch never leaves one machine's terminal under another's header.
        if machine.tunnel != nil { RemoteClientPane(id: machine.id).id(machine.id) } else { FallbackPane() }
    }
}

struct RemoteClientPane: View {
    @EnvironmentObject var app: AppModel
    let id: MachineID

    var body: some View {
        let client = app.remoteClients[id]
        let running = client?.terminal.running == true
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.inset.filled.and.person.filled").foregroundStyle(.secondary)
                Text("Herdr client \u{00b7} \(id.rawValue)").font(.system(size: 13, weight: .semibold))
                Spacer()
                if running { Button("Stop") { client?.terminal.stop() }.controlSize(.small) }
            }
            .padding(.horizontal, Space.md).frame(height: 32)
            Divider()
            if running, let terminal = client?.terminal {
                FallbackRep(controller: terminal)
            } else {
                VStack(spacing: Space.sm) {
                    Image(systemName: "terminal").font(.system(size: 26)).foregroundStyle(.tertiary)
                    Text("Herdr's client for \(id.rawValue)").font(.system(size: 14, weight: .medium))
                    if let spec = app.remoteSpec(id) {
                        Text("This runs herdr --remote \(spec.alias) --session \(spec.farSession). Herdr connects over its own SSH and may ask you to sign in here. The client is interactive: keys and mouse you use here go to Herdr on \(id.rawValue).")
                            .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                        if app.config.clientConfigPath == nil {
                            Toggle("Hide Herdr's own sidebar", isOn: $app.hideHerdrSidebar).toggleStyle(.checkbox).font(.system(size: 12))
                        }
                        if client?.terminal.endedByItself == true {
                            let code = client?.terminal.exitCode.map { " (exit code \($0))" } ?? ""
                            VStack(alignment: .leading, spacing: 4) {
                                Text("herdr --remote ended\(code).").font(.system(size: 11, weight: .medium))
                                if let why = client?.terminal.failureText, !app.privacy {
                                    Text(why).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                            .padding(Space.sm).frame(maxWidth: 460, alignment: .leading)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        }
                        if let error = client?.error {
                            Text(error).font(.system(size: 12)).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 460)
                        }
                        Button("Attach to \(id.rawValue)") { app.attachRemoteClient(machine: id) }
                            .buttonStyle(.borderedProminent)
                    } else {
                        // A `--remote` value the launch refused has a status line saying why, and no client.
                        Text("No client view: the settings of this machine were refused.").font(.system(size: 12)).foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
