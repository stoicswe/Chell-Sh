import SwiftUI

/// The Liquid Glass tab strip shown in the title bar.
struct TabBarView: View {
    @Bindable var model: WindowModel
    /// Width of all tabs laid out; the strip is no wider, so "+" follows the last tab.
    @State private var tabsWidth: CGFloat = 0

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
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { tabsWidth = $0 }
                }
            }
            .scrollClipDisabled()
            // Hugs the tabs; once they no longer fit it takes the space left and scrolls,
            // keeping "+" at the right edge.
            .frame(maxWidth: max(tabsWidth, 1))
            .layoutPriority(1)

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

            Spacer(minLength: 0)
        }
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .ignoresSafeArea()
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: model.tabs.map(\.id))
        .animation(.spring(response: 0.35, dampingFraction: 0.82), value: model.tabs.map { $0.group ?? "" })
        .coordinateSpace(.named(WindowModel.tabSpace))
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
                    .contentShape(Rectangle())
                    .contextMenu { GroupContextMenu(name: name, model: model) }
                    .modifier(GroupDropModifier(group: name, model: model, zone: .bar, cornerRadius: 8))
                    .help("Right-click to rename or ungroup")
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

    private var canClose: Bool { model.tabs.count > 1 }

    var body: some View {
        // A real Button: it wins over the title bar's window-drag gesture, so clicks always select.
        Button { model.onSelect(tab) } label: {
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
            }
            // Room for the close button is always reserved, so hovering never resizes the tab.
            .padding(.leading, 10)
            .padding(.trailing, canClose ? 24 : 10)
            .frame(minWidth: 64, maxWidth: 190, minHeight: 22)
            .background {
                if let c = tab.tabColor {
                    Capsule().fill(c.opacity(isSelected ? 0.38 : 0.18))
                } else if isSelected {
                    Capsule().fill(.primary.opacity(0.13))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if canClose {
                CloseTabButton(size: 14) { model.onClose(tab) }
                .padding(.trailing, 5)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .help("Close Tab")
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(tab.cwd)
        .contextMenu { TabContextMenu(tab: tab, model: model) }
        .modifier(TabDragModifier(tab: tab, model: model, zone: .bar))
    }
}


/// A tab's close button: a red Liquid Glass circle with a white x.
struct CloseTabButton: View {
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .glassEffect(.regular.tint(Color(red: 1.0, green: 0.27, blue: 0.23).opacity(0.9)).interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .pointerStyle(.default)   // a plain pointer over close, not the tab's grab hand
    }
}
