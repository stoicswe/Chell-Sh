import AppKit
import SwiftUI

/// The space a tab strip opens up where a dragged tab would land.
struct TabGap: Equatable {
    /// Position among the window's tabs, not counting the dragged one.
    var index: Int
    /// The group the tab would join there.
    var group: String?
    /// The dragged tab's size.
    var size: CGSize
}

/// Which tab strip a view belongs to; each reports its frames separately, since the hidden
/// layout keeps laying out too.
enum TabZone: Hashable { case bar, sidebar }

/// Runs tab drags. They are plain mouse drags (not system drag-and-drop, whose drag recognizer
/// swallows clicks that wobble by a point), so a drag starts only after the pointer moves a few
/// points and clicks always select. The dragged tab leaves its strip, so its view, and the
/// gesture on it, are gone: from then on the drag follows the app's mouse events.
@MainActor
final class TabDragCoordinator {
    static let shared = TabDragCoordinator()

    /// Opens the tab in a new window with its top-left near the given screen point.
    var onDetach: (UUID, NSPoint) -> Void = { _, _ in }

    /// Where the pointer is on screen (replaced in tests).
    var mouseLocation: () -> NSPoint = { NSEvent.mouseLocation }

    private(set) var draggingID: UUID?
    /// The lifted tab, following the pointer in a window of its own so it can leave the strip.
    private(set) var preview: NSPanel?
    private weak var source: WindowModel?
    /// The window whose strip has a gap open.
    private weak var hovered: WindowModel?
    private var size = CGSize.zero
    /// From the pointer to the preview's origin.
    private var grabOffset = CGVector.zero
    private var eventMonitor: Any?
    private var scrollTimer: Timer?

    /// Lifts the tab out of its strip. `translation` is how far the pointer has moved since
    /// the press (y down).
    func begin(_ tab: TerminalSession, in model: WindowModel, zone: TabZone, translation: CGSize, look: AnyView) {
        guard draggingID == nil, let index = model.tabs.firstIndex(where: { $0 === tab }) else { return }
        let mouse = mouseLocation()
        draggingID = tab.id
        source = model
        hovered = model
        size = model.frame(of: tab.id, in: zone)?.size ?? CGSize(width: 100, height: 22)
        NSCursor.closedHand.push()
        lift(tab, zone: zone, pressedAt: NSPoint(x: mouse.x - translation.width, y: mouse.y + translation.height), look: look)
        // Its own place is the first gap, so nothing jumps until the pointer moves on.
        let group = model.clusters.first { $0.tabs.count > 1 && $0.tabs.contains { $0 === tab } }?.name
        model.dropGap = TabGap(index: index, group: group, size: size)
        model.draggingID = tab.id

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) { event in
            let drag = TabDragCoordinator.shared
            switch event.type {
            case .leftMouseDragged: drag.moved()
            // After the window has handled the event itself.
            case .leftMouseUp: DispatchQueue.main.async { drag.drop() }
            case .keyDown where event.keyCode == 53:   // Esc puts the tab back
                drag.cancel()
                return nil
            default: break
            }
            return event
        }
        let timer = Timer(timeInterval: 0.12, repeats: true) { _ in
            MainActor.assumeIsolated { TabDragCoordinator.shared.scrollNearEdges() }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrollTimer = timer
        moved()
    }

    /// Follows the pointer, opening a gap in the strip under it.
    func moved() {
        guard let id = draggingID else { return }
        guard TerminalWindowController.owner(of: id) != nil else { cancel(); return }   // its shell exited
        let mouse = mouseLocation()
        preview?.setFrameOrigin(NSPoint(x: mouse.x + grabOffset.dx, y: mouse.y + grabOffset.dy))
        let controller = window(at: mouse)
        let gap = controller?.gap(atScreenPoint: mouse, dragging: id, size: size)
        if hovered !== controller?.model { hovered?.dropGap = nil }
        hovered = controller?.model
        if hovered?.dropGap != gap { hovered?.dropGap = gap }
    }

    /// Lets go: into the open gap, into a new window if outside every Chell window, or else
    /// back where the tab came from.
    func drop() {
        guard let id = draggingID else { return }
        moved()
        guard draggingID != nil else { return }
        let point = mouseLocation()
        let controller = window(at: point)
        let gap = controller?.model.dropGap
        // One change for the strips: the gap turns into the tab.
        if let controller {
            if let gap { controller.drop(id, in: gap) }
            cancel()
        } else {
            cancel()
            onDetach(id, point)
        }
    }

    /// Ends the drag, leaving the tab where the model has it.
    func cancel() {
        guard draggingID != nil else { return }
        draggingID = nil
        source?.draggingID = nil
        source?.dropGap = nil
        source = nil
        hovered?.dropGap = nil
        hovered = nil
        preview?.orderOut(nil)
        preview = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        scrollTimer?.invalidate()
        scrollTimer = nil
        NSCursor.pop()
    }

    /// Scrolls the tab bar under the pointer when it is held near an end.
    private func scrollNearEdges() {
        guard let id = draggingID else { return }
        let mouse = mouseLocation()
        if let c = window(at: mouse), AppSettings.shared.tabLayout == .horizontal,
           c.gap(atScreenPoint: mouse, dragging: id, size: size) != nil {
            let x = c.stripPoint(fromScreen: mouse).x
            let strip = c.model.tabStripFrame
            if x < strip.minX + 40 { c.model.onWheelOverTabs(-40) }
            else if x > strip.maxX - 40 { c.model.onWheelOverTabs(40) }
        }
        moved()
    }

    /// Shows the whole tab in a click-through window, exactly over the one in the strip.
    private func lift(_ tab: TerminalSession, zone: TabZone, pressedAt press: NSPoint, look: AnyView) {
        guard let (controller, _) = TerminalWindowController.owner(of: tab.id),
              let frame = controller.screenFrame(of: tab.id, in: zone) else { return }
        // In the bar, the tab's capsule reaches a little past its label.
        let rim: CGFloat = zone == .bar ? 2 : 0
        let margin: CGFloat = 14   // room for the shadow
        let outer = frame.insetBy(dx: -margin - rim, dy: -margin - rim)
        let panel = NSPanel(contentRect: outer, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = controller.window?.effectiveAppearance
        let host = NSHostingView(rootView: look
            .frame(width: frame.width + rim * 2, height: frame.height + rim * 2)
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            .padding(margin))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(outer, display: true)
        panel.orderFrontRegardless()
        grabOffset = CGVector(dx: outer.minX - press.x, dy: outer.minY - press.y)
        preview = panel
    }

    /// The Chell window in front at a screen point; nil if another app's window or the desktop
    /// is there.
    private func window(at point: NSPoint) -> TerminalWindowController? {
        // The lifted tab is always right under the pointer: look below it.
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: preview?.windowNumber ?? 0)
        guard let window = NSApp.window(withWindowNumber: number) else { return nil }
        return TerminalWindowController.all.compactMap(\.value).first { $0.window === window }
    }
}

extension WindowModel {
    static let tabSpace = "chell.tabs"

}

/// The glass a dragged tab is lifted off on.
struct LiftedTab<Label: View, S: Shape>: View {
    let tab: TerminalSession
    let shape: S
    @ViewBuilder let label: Label

    var body: some View {
        label
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular.tint((tab.tabColor ?? .clear).opacity(0.22)), in: shape)
            .clipShape(shape)
    }
}

/// Makes a tab draggable and reports its frame for drop targeting.
struct TabDragModifier: ViewModifier {
    let tab: TerminalSession
    @Bindable var model: WindowModel
    let zone: TabZone
    /// How the tab looks while it is dragged.
    let preview: () -> AnyView
    /// Identifies this view's frame entry. While a tab animates between groups SwiftUI keeps an
    /// old and a new copy, both reporting; each removes only its own entry when it goes.
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(WindowModel.tabSpace)) }) { f in
                model.tabFrames[zone, default: [:]][tab.id, default: [:]][token] = f
            }
            .onDisappear { model.tabFrames[zone]?[tab.id]?[token] = nil }
            // An open hand says the tab can be dragged; the coordinator closes it while dragging.
            .pointerStyle(.grabIdle)
            // Only after 4 points of movement, and alongside the tab's button, so clicks still select.
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { v in
                        TabDragCoordinator.shared.begin(tab, in: model, zone: zone, translation: v.translation, look: preview())
                    })
    }
}

/// The open space a dragged tab would drop into.
struct GapView<S: Shape>: View {
    let shape: S
    /// Nil stretches across the sidebar.
    var width: CGFloat?
    let height: CGFloat

    var body: some View {
        shape.fill(.primary.opacity(0.07))
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .transition(.opacity)
    }
}

/// Reports a group header's frame so a tab dropped on it joins the group.
struct GroupDropModifier: ViewModifier {
    let group: String
    @Bindable var model: WindowModel
    let zone: TabZone
    var cornerRadius: CGFloat = 12
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(WindowModel.tabSpace)) }) { f in
                model.groupFrames[zone, default: [:]][group, default: [:]][token] = f
            }
            .onDisappear { model.groupFrames[zone]?[group]?[token] = nil }
            .overlay {
                if model.dropGap?.group == group {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
    }
}
