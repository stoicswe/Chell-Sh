import SwiftUI
import Observation

/// Tabs of one window and their AI-assigned grouping.
@Observable
final class WindowModel {
    var tabs: [TerminalSession] = []
    var selectedID: UUID?
    var isOrganizing = false
    var engineLabel = ""
    /// Group sections folded closed in the vertical sidebar.
    var collapsedGroups: Set<String> = []

    @ObservationIgnored var onNewTab: () -> Void = {}
    @ObservationIgnored var onSelect: (TerminalSession) -> Void = { _ in }
    @ObservationIgnored var onClose: (TerminalSession) -> Void = { _ in }
    @ObservationIgnored var onRename: (TerminalSession) -> Void = { _ in }
    @ObservationIgnored var onOrganize: () -> Void = {}
    @ObservationIgnored var onUngroup: (TerminalSession) -> Void = { _ in }
    /// Asks for a name and puts the tab in a new group.
    @ObservationIgnored var onNewGroup: (TerminalSession) -> Void = { _ in }
    @ObservationIgnored var onMoveToGroup: (TerminalSession, String) -> Void = { _, _ in }
    @ObservationIgnored var onRenameGroup: (String) -> Void = { _ in }
    @ObservationIgnored var onDissolveGroup: (String) -> Void = { _ in }
    @ObservationIgnored var onNewTabInGroup: (String) -> Void = { _ in }
    /// A dragged tab (by id, possibly from another window) was dropped on a tab.
    @ObservationIgnored var onDropTab: (UUID, TerminalSession) -> Void = { _, _ in }
    /// A dragged tab was dropped on a group header, or on empty bar space (nil: no group).
    @ObservationIgnored var onDropOnGroup: (UUID, String?) -> Void = { _, _ in }

    /// The tab being dragged in this window, and the drop target under the pointer.
    var draggingID: UUID?
    var dropHighlight: TabDropTarget?
    /// Where tabs and group headers sit, in each tab strip's own coordinates (top-left origin),
    /// per view copy (see TabDragModifier).
    @ObservationIgnored var tabFrames: [TabZone: [UUID: [UUID: CGRect]]] = [:]
    @ObservationIgnored var groupFrames: [TabZone: [String: [UUID: CGRect]]] = [:]

    /// A frame of the tab in a strip, if it is laid out there.
    func frame(of id: UUID, in zone: TabZone) -> CGRect? { tabFrames[zone]?[id]?.values.first }

    /// The group a tab is shown in: groups the user made always count; automatic ones only
    /// while AI organization is on.
    static func visibleGroup(of t: TerminalSession) -> String? {
        t.manualGroup || AppSettings.shared.aiTabOrganization ? t.group : nil
    }

    /// Names of the groups shown in this window, in tab order.
    var groupNames: [String] {
        var out: [String] = []
        for t in tabs { if let g = WindowModel.visibleGroup(of: t), !out.contains(g) { out.append(g) } }
        return out
    }

    var selected: TerminalSession? { tabs.first { $0.id == selectedID } }

    struct Cluster: Identifiable {
        let id: String
        let name: String?
        let tabs: [TerminalSession]
        let color: Color
    }

    /// Consecutive tabs sharing a group are shown together in one glass capsule.
    var clusters: [Cluster] {
        var out: [Cluster] = []
        var current: [TerminalSession] = []
        var currentGroup: String?
        func flush() {
            guard !current.isEmpty else { return }
            // An automatic group needs two tabs to be worth showing; one the user made always shows.
            let named = current.count > 1 || current.contains(where: \.manualGroup) ? currentGroup : nil
            out.append(Cluster(id: current.map(\.id.uuidString).joined(), name: named, tabs: current,
                               color: named.map(WindowModel.color(for:)) ?? .clear))
            current = []
        }
        for t in tabs {
            let g = WindowModel.visibleGroup(of: t)
            if g == nil || g != currentGroup { flush() }
            currentGroup = g
            current.append(t)
        }
        flush()
        return out
    }

    static func color(for group: String) -> Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .mint, .cyan, .yellow]
        var h: UInt32 = 2166136261
        for b in group.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return palette[Int(h % UInt32(palette.count))]
    }
}
