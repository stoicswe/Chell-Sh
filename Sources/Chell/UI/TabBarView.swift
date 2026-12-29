import SwiftUI

/// The Liquid Glass tab strip shown in the title bar.
struct TabBarView: View {
    @Bindable var model: WindowModel
    /// Width of all tabs laid out; the strip is no wider, so "+" follows the last tab.
    @State private var tabsWidth: CGFloat = 0
    @State private var position = ScrollPosition()
    @State private var scroll = ScrollMetrics()
    /// Where wheel notches are heading, so quick ones add up while the strip is still moving.
    @State private var wheelTarget: CGFloat?

    /// How far the tabs fade out at an edge that has more tabs past it.
    fileprivate static let fadeWidth: CGFloat = 32

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat = 0
        var maxOffset: CGFloat = 0
        /// Fades grow in with the first points scrolled, rather than popping in.
        var leadingFade: CGFloat { min(max(offset, 0), TabBarView.fadeWidth) }
        var trailingFade: CGFloat { min(max(maxOffset - offset, 0), TabBarView.fadeWidth) }
    }

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    GlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            ForEach(model.clusters) { cluster in
                                if let gap = cluster.gap {
                                    GapView(shape: Capsule(), width: gap.size.width + 4, height: gap.size.height + 4)
                                } else {
                                    ClusterView(cluster: cluster, model: model)
                                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                                }
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 6)   // keeps the glass edges clear of the scroll view's clipping
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { tabsWidth = $0 }
                    }
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: ScrollMetrics.self, of: {
                    ScrollMetrics(offset: $0.contentOffset.x, maxOffset: max(0, $0.contentSize.width - $0.containerSize.width))
                }) { scroll = $1 }
                .onScrollPhaseChange { _, phase in if phase == .idle { wheelTarget = nil } }
                .mask { edgeFade }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(WindowModel.tabSpace)) }) { model.tabStripFrame = $0 }
                .onChange(of: model.selectedID, initial: true) { _, id in
                    guard let id else { return }
                    // Once a new tab has been laid out.
                    DispatchQueue.main.async {
                        withAnimation(.smooth(duration: 0.3)) {
                            // All the way for the first tab, to show its group's name too.
                            if id == model.tabs.first?.id { position.scrollTo(edge: .leading) }
                            else { proxy.scrollTo(TabScrollID(tab: id)) }
                        }
                    }
                }
                .onAppear { model.onWheelOverTabs = { wheel(by: $0) } }
            }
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
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: model.dropGap)
        .coordinateSpace(.named(WindowModel.tabSpace))
    }

    /// Opaque, except toward an edge that has more tabs past it.
    private var edgeFade: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: scroll.leadingFade)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: scroll.trailingFade)
        }
    }

    private func wheel(by delta: CGFloat) {
        let x = min(max((wheelTarget ?? scroll.offset) + delta, 0), scroll.maxOffset)
        guard x != scroll.offset else { return }
        wheelTarget = x
        withAnimation(.smooth(duration: 0.2)) { position.scrollTo(x: x) }
    }
}

/// Scroll target of a tab: the tab plus the fade on either side, so a tab scrolled to is
/// never left under the fade.
private struct TabScrollID: Hashable { let tab: UUID }

/// Hosts the tab bar. A mouse wheel only turns vertically, which a horizontal scroll view
/// ignores, so its notches are taken here and scroll the tabs sideways. Trackpads and
/// horizontal wheels go to the scroll view as usual.
final class TabBarHostingView: NSHostingView<TabBarView> {
    /// The event being handled (replaced in tests).
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    private static func isVerticalWheel(_ e: NSEvent) -> Bool {
        e.type == .scrollWheel && !e.hasPreciseScrollingDeltas && abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit != nil, let e = currentEvent(), TabBarHostingView.isVerticalWheel(e) { return self }
        return hit
    }

    override func scrollWheel(with event: NSEvent) {
        guard TabBarHostingView.isVerticalWheel(event) else { return super.scrollWheel(with: event) }
        // At least a third of a tab per notch, however slowly the wheel turns.
        let step = max(abs(event.scrollingDeltaY) * 20, 60)
        rootView.model.onWheelOverTabs(event.scrollingDeltaY > 0 ? -step : step)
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
            ForEach(cluster.slots) { slot in
                switch slot {
                case .tab(let tab): TabPill(tab: tab, model: model, grouped: cluster.name != nil)
                case .gap(let gap): GapView(shape: Capsule(), width: gap.size.width, height: gap.size.height)
                }
            }
        }
        .padding(2)
        .glassEffect(cluster.name != nil ? .regular.tint(cluster.color.opacity(0.22)).interactive() : .regular.interactive(),
                     in: .capsule)
    }
}

private struct TabPillLabel: View {
    let tab: TerminalSession
    let isSelected: Bool
    let canClose: Bool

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
            TabPillLabel(tab: tab, isSelected: isSelected, canClose: canClose)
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
        .modifier(TabDragModifier(tab: tab, model: model, zone: .bar) {
            AnyView(LiftedTab(tab: tab, shape: Capsule()) { TabPillLabel(tab: tab, isSelected: isSelected, canClose: canClose) })
        })
        .background {
            Color.clear
                .id(TabScrollID(tab: tab.id))   // inside the padding, so its frame is the wider one
                .padding(.horizontal, -TabBarView.fadeWidth)
                .allowsHitTesting(false)
        }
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
