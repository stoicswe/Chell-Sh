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
            let named = current.count > 1 ? currentGroup : nil
            out.append(Cluster(id: current.map(\.id.uuidString).joined(), name: named, tabs: current,
                               color: named.map(WindowModel.color(for:)) ?? .clear))
            current = []
        }
        for t in tabs {
            let g = AppSettings.shared.aiTabOrganization ? t.group : nil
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
