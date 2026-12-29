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

    /// The tab being dragged out of this window; the strips lay out without it.
    var draggingID: UUID?
    /// Where a dragged tab, of this or another window, would land here.
    var dropGap: TabGap?
    /// Where tabs and group headers sit, in each tab strip's own coordinates (top-left origin),
    /// per view copy (see TabDragModifier).
    @ObservationIgnored var tabFrames: [TabZone: [UUID: [UUID: CGRect]]] = [:]
    @ObservationIgnored var groupFrames: [TabZone: [String: [UUID: CGRect]]] = [:]

    /// The visible part of the horizontal tab strip; tabs scrolled out of it can't be dropped on.
    @ObservationIgnored var tabStripFrame: CGRect = .infinite
    /// A mouse wheel turned over the horizontal tabs: scroll them by this many points.
    @ObservationIgnored var onWheelOverTabs: (CGFloat) -> Void = { _ in }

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

    enum Slot: Identifiable {
        case tab(TerminalSession)
        case gap(TabGap)
        var id: String {
            switch self {
            case .tab(let t): t.id.uuidString
            case .gap: "gap"
            }
        }
    }

    struct Cluster: Identifiable {
        let id: String
        let name: String?
        let slots: [Slot]
        let color: Color

        var tabs: [TerminalSession] { slots.compactMap { if case .tab(let t) = $0 { t } else { nil } } }
        /// Set if this is only the space for a dragged tab, outside any group.
        var gap: TabGap? { if name == nil, slots.count == 1, case .gap(let g) = slots[0] { g } else { nil } }
    }

    /// Consecutive tabs sharing a group are shown together in one glass capsule. A tab being
    /// dragged is left out, and the gap for one is put in.
    var clusters: [Cluster] {
        var out: [Cluster] = []
        var current: [Slot] = []
        var currentGroup: String?
        let dragged = tabs.first { $0.id == draggingID }
        let gap = dropGap
        func flush() {
            defer { current = [] }
            guard !current.isEmpty else { return }
            let members = current.compactMap { if case .tab(let t) = $0 { t } else { nil } }
            // An automatic group needs two tabs to be worth showing; one the user made always
            // shows. The dragged tab still counts, so its group doesn't dissolve under the drag.
            let count = members.count + (dragged.flatMap(WindowModel.visibleGroup) == currentGroup ? 1 : 0)
            let named = count > 1 || members.contains(where: \.manualGroup) ? currentGroup : nil
            // The same while tabs come and go, so a group's capsule isn't rebuilt.
            let id = named.map { n in "group \(n) \(out.count { $0.name == n })" } ?? current[0].id
            out.append(Cluster(id: id, name: named, slots: current, color: named.map(WindowModel.color(for:)) ?? .clear))
        }
        func openGap(_ gap: TabGap) {
            if gap.group == nil || gap.group != currentGroup { flush() }
            currentGroup = gap.group
            current.append(.gap(gap))
        }
        for (i, t) in tabs.filter({ $0 !== dragged }).enumerated() {
            if let gap, gap.index == i { openGap(gap) }
            let g = WindowModel.visibleGroup(of: t)
            if g == nil || g != currentGroup { flush() }
            currentGroup = g
            current.append(.tab(t))
        }
        if let gap, gap.index >= tabs.count - (dragged == nil ? 0 : 1) { openGap(gap) }
        flush()
        return out
    }

    /// Where a dragged tab would land for a pointer at `position` along a strip: x in the bar,
    /// y in the sidebar. The gap already open is taken into account, so it doesn't flicker as
    /// tabs move aside for it.
    func gap(at position: CGFloat, in zone: TabZone, dragging id: UUID, size: CGSize) -> TabGap {
        let others = tabs.filter { $0.id != id }
        func span(_ r: CGRect) -> ClosedRange<CGFloat> { zone == .bar ? r.minX...r.maxX : r.minY...r.maxY }
        func header(_ g: String) -> ClosedRange<CGFloat>? { groupFrames[zone]?[g]?.values.first.map(span) }
        var shownGroup: [UUID: String] = [:]
        for c in clusters { for t in c.tabs { shownGroup[t.id] = c.name } }

        // On a folded section: into it, at the end.
        if zone == .sidebar {
            for g in collapsedGroups {
                if header(g)?.contains(position) == true, let last = others.lastIndex(where: { shownGroup[$0.id] == g }) {
                    return TabGap(index: last + 1, group: g, size: size)
                }
            }
        }
        // Tabs in folded sections have no place of their own.
        func place(_ t: TerminalSession) -> ClosedRange<CGFloat>? {
            if zone == .sidebar, let g = shownGroup[t.id], collapsedGroups.contains(g) { return nil }
            return frame(of: t.id, in: zone).map(span)
        }
        var index = others.count
        if zone == .sidebar || position <= tabStripFrame.maxX {   // past the strip, over "+": at the end
            index = others.firstIndex { t in place(t).map { ($0.lowerBound + $0.upperBound) / 2 > position } ?? false } ?? others.count
        }
        let before = index > 0 ? others[index - 1] : nil
        let after = index < others.count ? others[index] : nil
        let groupBefore = before.flatMap { place($0) == nil ? nil : shownGroup[$0.id] }
        let groupAfter = after.flatMap { shownGroup[$0.id] }

        var group: String?
        if let g = groupAfter, g == groupBefore {
            group = g
        } else if let g = groupAfter, let h = header(g), position >= h.lowerBound {
            group = g   // between a group's name and its first tab
        } else if let g = groupBefore, let last = before.flatMap(place), position <= tabStripFrame.maxX || zone == .sidebar {
            // Over a group's last tab, or the gap already open after it.
            let open = dropGap.map { $0.group == g && $0.index == index } ?? false
            let length = zone == .bar ? size.width : size.height
            if position <= last.upperBound + (open ? length + 4 : 0) { group = g }
        }
        return TabGap(index: index, group: group, size: size)
    }

    static func color(for group: String) -> Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .mint, .cyan, .yellow]
        var h: UInt32 = 2166136261
        for b in group.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return palette[Int(h % UInt32(palette.count))]
    }
}
