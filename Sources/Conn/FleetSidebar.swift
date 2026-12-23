// The grouped SPACES list (multi-machine slice H3b; README "Machines"): with two or more machines each machine gets a header (its dot, its name, a fold control) and its own spaces under it. With one
// machine the sidebar draws its list as it always did (`SpacesList` in MainView.swift) and none of this shows.
import SwiftUI
import ConnCore

/// One line of the grouped list: a machine's header or one of its spaces. A flat list, so the scroll view snaps to whole lines.
private enum GroupedSpacesLine: Identifiable {
    case header(FleetGroup)
    case space(FleetGroup, Workspace)

    var id: String {
        switch self {
        case .header(let g): return "h:\(g.id.rawValue)"
        case .space(let g, let w): return "s:\(g.id.rawValue):\(w.id)"
        }
    }
}

struct FleetSpacesList: View {
    @EnvironmentObject var app: AppModel
    let groups: [FleetGroup]
    let selected: AgentRef?
    let selectedWorkspaceID: String?
    let privacy: Bool

    private var lines: [GroupedSpacesLine] {
        groups.flatMap { g in [GroupedSpacesLine.header(g)] + (g.collapsed ? [] : g.workspaces.map { GroupedSpacesLine.space(g, $0) }) }
    }

    var body: some View {
        let fit = SidebarLayout.groupedSpacesList(groups: groups.map { ($0.workspaces.count, $0.collapsed) })
        ScrollView {
            LazyVStack(spacing: SidebarLayout.rowSpacing) {
                ForEach(lines) { line in
                    switch line {
                    case .header(let g): MachineGroupHeader(group: g) { app.toggleFold(g.id) }
                    case .space(let g, let w):
                        SidebarRow(selected: g.id == selected?.machine && w.id == selectedWorkspaceID, action: { app.sidebarOpenWorkspace(w.id, on: g.id) }, height: SidebarLayout.spaceRowHeight) {
                            StateGlyph(state: w.state, size: 11)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.label).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                    .redacted(reason: privacy ? .placeholder : [])
                                Text("\(w.tabCount) tab\(w.tabCount == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .opacity(g.dimmed ? 0.55 : 1)
                        .accessibilityIdentifier("space-row-\(g.id.rawValue)-\(w.id)")
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Space.xs)
        }
        .scrollTargetBehavior(.viewAligned)
        .frame(height: fit.height)
    }
}

/// A machine's header: its link dot, its name, what is wrong (a machine that is down says since when) or how many spaces it has, and a chevron that folds the group.
struct MachineGroupHeader: View {
    let group: FleetGroup
    let toggle: () -> Void
    @EnvironmentObject var app: AppModel
    @State private var hover = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Space.sm) {
                Image(systemName: group.collapsed ? "chevron.right" : "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary).frame(width: 8)
                MachineDot(level: group.level, fixture: app.machine(group.id)?.link == .fixture)
                Text(group.label).font(.system(size: 11, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: Space.xs)
                Text(group.note ?? "\(group.workspaces.count)").font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
            .padding(.horizontal, Space.sm)
            .frame(height: SidebarLayout.spaceRowHeight)
            .background(hover ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(group.collapsed ? "Show the spaces of \(group.label)" : "Fold the spaces of \(group.label)")
        .accessibilityIdentifier("machine-group-\(group.id.rawValue)")
        .accessibilityLabel("\(group.label), \(group.level.words), \(group.collapsed ? "folded" : "open")")
    }
}
