import SwiftUI

/// Sidebar layout: a floating Liquid Glass panel listing tabs, with AI groups as
/// collapsible sections.
struct VerticalTabsView: View {
    @Bindable var model: WindowModel
    /// Height of the title-bar row (the traffic lights sit in it).
    var headerHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                if model.isOrganizing {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .symbolEffect(.pulse, options: .repeating)
                        .help("Organizing tabs with \(model.engineLabel)")
                }
                Button(action: model.onNewTab) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 14, height: 14)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("New Tab (⌘N)")
            }
            .padding(.horizontal, 8)
            .frame(height: headerHeight)
            .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.clusters) { cluster in
                        if let gap = cluster.gap {
                            GapView(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), height: gap.size.height)
                        } else {
                            SidebarSection(cluster: cluster, model: model)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(6)
        .ignoresSafeArea()
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.tabs.map(\.id))
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.tabs.map { $0.group ?? "" })
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.collapsedGroups)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: model.dropGap)
        .coordinateSpace(.named(WindowModel.tabSpace))
    }
}

private struct SidebarSection: View {
    let cluster: WindowModel.Cluster
    @Bindable var model: WindowModel

    private var collapsed: Bool { cluster.name.map { model.collapsedGroups.contains($0) } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name = cluster.name {
                Button {
                    if collapsed { model.collapsedGroups.remove(name) } else { model.collapsedGroups.insert(name) }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(cluster.color).frame(width: 7, height: 7)
                        Text(name)
                            .font(.system(size: 10, weight: .bold))
                            .textCase(.uppercase)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(cluster.tabs.count)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(collapsed ? 0 : 90))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { GroupContextMenu(name: name, model: model) }
                .modifier(GroupDropModifier(group: name, model: model, zone: .sidebar, cornerRadius: 8))
            }
            if !collapsed {
                ForEach(cluster.slots) { slot in
                    switch slot {
                    case .tab(let tab):
                        SidebarRow(tab: tab, model: model, tint: cluster.name != nil ? cluster.color : nil)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    case .gap(let gap):
                        GapView(shape: RoundedRectangle(cornerRadius: 9, style: .continuous), height: gap.size.height)
                    }
                }
            }
        }
        .padding(cluster.name != nil ? 3 : 0)
        .background {
            if cluster.name != nil {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(cluster.color.opacity(0.08))
            }
        }
    }
}

private struct SidebarRow: View {
    let tab: TerminalSession
    @Bindable var model: WindowModel
    let tint: Color?
    @State private var hovering = false

    private var isSelected: Bool { model.selectedID == tab.id }

    private var icon: String {
        if tab.isSecureInput { return "lock.fill" }
        if tab.runningCommand != nil { return "play.fill" }
        return "terminal"
    }

    private var subtitle: String {
        if let cmd = tab.runningCommand { return cmd }
        return tab.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    var body: some View {
        Button { model.onSelect(tab) } label: { row(selected: isSelected) }
            .buttonStyle(.plain)
            .overlay(alignment: .trailing) {
                if model.tabs.count > 1 {
                    CloseTabButton(size: 16) { model.onClose(tab) }
                    .padding(.trailing, 8)
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                    .help("Close Tab")
                }
            }
            .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
            .help(tab.cwd)
            .contextMenu { TabContextMenu(tab: tab, model: model) }
            .modifier(TabDragModifier(tab: tab, model: model, zone: .sidebar) {
                AnyView(LiftedTab(tab: tab, shape: RoundedRectangle(cornerRadius: 9, style: .continuous)) { row(selected: isSelected) })
            })
    }

    private func row(selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tab.isSecureInput ? AnyShapeStyle(.orange) : AnyShapeStyle(tab.tabColor ?? tint ?? .secondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
            if tab.hasBell && !selected {
                Circle().fill(.orange).frame(width: 6, height: 6)
            }
            if model.tabs.count > 1 { Color.clear.frame(width: 16, height: 16) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
            if let c = tab.tabColor {
                shape.fill(c.opacity(selected ? 0.34 : hovering ? 0.24 : 0.16))
            } else if selected { shape.fill(.primary.opacity(0.12)) }
            else if hovering { shape.fill(.primary.opacity(0.05)) }
        }
        .contentShape(Rectangle())
    }
}

/// Right-click menu shared by both tab layouts.
struct TabContextMenu: View {
    let tab: TerminalSession
    @Bindable var model: WindowModel

    var body: some View {
        Button("Rename Tab…") { model.onRename(tab) }
        if tab.userName != nil { Button("Use Automatic Name") { tab.userName = nil } }
        Menu("Group") {
            Button("New Group…") { model.onNewGroup(tab) }
            let others = model.groupNames.filter { $0 != WindowModel.visibleGroup(of: tab) }
            if !others.isEmpty {
                Divider()
                ForEach(others, id: \.self) { name in
                    Button("Move to “\(name)”") { model.onMoveToGroup(tab, name) }
                }
            }
            if WindowModel.visibleGroup(of: tab) != nil {
                Divider()
                Button("Remove from Group") { model.onUngroup(tab) }
            }
        }
        Button("Organize Tabs Now") { model.onOrganize() }
        Divider()
        Menu("Tab Color") {
            Picker("Tab Color", selection: Binding(get: { tab.colorID ?? "" }, set: { tab.colorID = $0.isEmpty ? nil : $0 })) {
                Text("None").tag("")
                Divider()
                ForEach(CursorPresets.all) { p in
                    Label { Text(p.name) } icon: { Image(nsImage: SchemeSwatch.dot(p.color.nsColor)) }.tag(p.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Divider()
        Button(AppSettings.shared.tabLayout == .vertical ? "Show Tabs on Top" : "Show Tabs in Sidebar") {
            AppSettings.shared.tabLayout = AppSettings.shared.tabLayout == .vertical ? .horizontal : .vertical
        }
        Divider()
        Button("Close Tab") { model.onClose(tab) }
    }
}


/// Actions for a whole group, from its header in either tab layout.
struct GroupContextMenu: View {
    let name: String
    @Bindable var model: WindowModel

    var body: some View {
        Button("New Tab in Group") { model.onNewTabInGroup(name) }
        Button("Rename Group…") { model.onRenameGroup(name) }
        Divider()
        Button("Ungroup Tabs") { model.onDissolveGroup(name) }
    }
}
