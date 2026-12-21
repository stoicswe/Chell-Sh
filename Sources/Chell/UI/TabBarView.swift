import SwiftUI

/// The Liquid Glass tab strip shown in the title bar.
struct TabBarView: View {
    @Bindable var model: WindowModel

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(model.clusters) { cluster in
                            ClusterView(cluster: cluster, model: model)
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
            .scrollClipDisabled()

            if model.isOrganizing {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .symbolEffect(.pulse, options: .repeating)
                    .help("Organizing tabs with \(model.engineLabel)")
            }

            Button(action: model.onNewTab) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help("New Tab (⌘N)")
        }
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea()
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: model.tabs.map(\.id))
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: model.tabs.map { $0.group ?? "" })
    }
}

private struct ClusterView: View {
    let cluster: WindowModel.Cluster
    @Bindable var model: WindowModel

    var body: some View {
        HStack(spacing: 2) {
            if let name = cluster.name {
                Text(name)
                    .font(.system(size: 10, weight: .bold))
                    .textCase(.uppercase)
                    .foregroundStyle(cluster.color)
                    .padding(.leading, 8)
                    .padding(.trailing, 2)
                    .lineLimit(1)
            }
            ForEach(cluster.tabs) { tab in
                TabPill(tab: tab, model: model, grouped: cluster.name != nil)
            }
        }
        .padding(2)
        .glassEffect(cluster.name != nil ? .regular.tint(cluster.color.opacity(0.22)).interactive() : .regular.interactive(),
                     in: .capsule)
    }
}

private struct TabPill: View {
    let tab: TerminalSession
    @Bindable var model: WindowModel
    let grouped: Bool
    @State private var hovering = false

    private var isSelected: Bool { model.selectedID == tab.id }

    var body: some View {
        HStack(spacing: 5) {
            if tab.isSecureInput {
                Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
            } else if tab.hasBell && !isSelected {
                Circle().fill(.orange).frame(width: 6, height: 6)
            } else if tab.runningCommand != nil {
                Circle().fill(.green.opacity(0.8)).frame(width: 5, height: 5)
            }
            Text(tab.displayTitle)
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
            if hovering && model.tabs.count > 1 {
                Button { model.onClose(tab) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .background(Circle().fill(.primary.opacity(0.1)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 64, maxWidth: 190, minHeight: 22)
        .background {
            if isSelected { Capsule().fill(.primary.opacity(0.13)) }
        }
        .contentShape(Capsule())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .onTapGesture { model.onSelect(tab) }
        .help(tab.cwd)
        .contextMenu {
            Button("Rename Tab…") { model.onRename(tab) }
            if tab.userName != nil { Button("Use Automatic Name") { tab.userName = nil } }
            if tab.group != nil { Button("Remove from Group") { model.onUngroup(tab) } }
            Button("Organize Tabs Now") { model.onOrganize() }
            Divider()
            Button("Close Tab") { model.onClose(tab) }
        }
    }
}
