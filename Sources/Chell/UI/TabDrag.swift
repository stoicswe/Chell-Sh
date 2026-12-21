import AppKit
import SwiftUI

/// Where a tab can be dropped inside one window.
enum TabDropTarget: Equatable {
    case tab(UUID)
    case group(String)
    case bar            // empty tab bar or sidebar space: out of any group, at the end
}

/// Which tab strip a view belongs to; each reports its frames separately, since the hidden
/// layout keeps laying out too.
enum TabZone: Hashable { case bar, sidebar }

/// Runs tab drags. They are plain mouse drags (not system drag-and-drop, whose drag recognizer
/// swallows clicks that wobble by a point), so a drag starts only after the pointer moves a few
/// points and clicks always select. The drop target is found from the pointer's screen position.
@MainActor
final class TabDragCoordinator {
    static let shared = TabDragCoordinator()

    /// Opens the tab in a new window with its top-left near the given screen point.
    var onDetach: (UUID, NSPoint) -> Void = { _, _ in }

    private(set) var draggingID: UUID?
    private weak var highlighted: WindowModel?

    func dragChanged(_ tab: TerminalSession, in model: WindowModel) {
        if draggingID == nil {
            draggingID = tab.id
            model.draggingID = tab.id
            NSCursor.closedHand.push()
        }
        let (controller, target) = TabDragCoordinator.target(at: NSEvent.mouseLocation)
        let highlight = target.flatMap { $0 == .tab(tab.id) ? nil : $0 }
        if highlighted !== controller?.model { highlighted?.dropHighlight = nil }
        highlighted = controller?.model
        if controller?.model.dropHighlight != highlight { controller?.model.dropHighlight = highlight }
    }

    func dragEnded(_ tab: TerminalSession, in model: WindowModel) {
        guard draggingID == tab.id else { return }
        draggingID = nil
        model.draggingID = nil
        highlighted?.dropHighlight = nil
        highlighted = nil
        NSCursor.pop()

        let point = NSEvent.mouseLocation
        let (controller, target) = TabDragCoordinator.target(at: point)
        if let controller {
            if let target, target != .tab(tab.id) { controller.drop(tab.id, on: target) }
        } else {
            onDetach(tab.id, point)
        }
    }

    /// The Chell window in front at a screen point (nil if another app's window or the desktop
    /// is there), and the drop target in it.
    static func target(at point: NSPoint) -> (TerminalWindowController?, TabDropTarget?) {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number),
              let controller = TerminalWindowController.all.compactMap(\.value).first(where: { $0.window === window })
        else { return (nil, nil) }
        return (controller, controller.dropTarget(atScreenPoint: point))
    }
}

extension WindowModel {
    static let tabSpace = "chell.tabs"

}

/// Makes a tab draggable and reports its frame for drop targeting.
struct TabDragModifier: ViewModifier {
    let tab: TerminalSession
    @Bindable var model: WindowModel
    let zone: TabZone
    var cornerRadius: CGFloat? = nil
    @State private var offset: CGSize = .zero
    /// Identifies this view's frame entry. While a tab animates between groups SwiftUI keeps an
    /// old and a new copy, both reporting; each removes only its own entry when it goes.
    @State private var token = UUID()

    private var isDragged: Bool { model.draggingID == tab.id }
    private var isTarget: Bool { model.dropHighlight == .tab(tab.id) }

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(WindowModel.tabSpace)) }) { f in
                model.tabFrames[zone, default: [:]][tab.id, default: [:]][token] = f
            }
            .onDisappear { model.tabFrames[zone]?[tab.id]?[token] = nil }
            .overlay {
                if isTarget {
                    shape.stroke(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
            // An open hand says the tab can be dragged; closed while dragging.
            .pointerStyle(isDragged ? .grabActive : .grabIdle)
            .opacity(isDragged ? 0.75 : 1)
            .offset(isDragged ? offset : .zero)
            .zIndex(isDragged ? 1 : 0)
            // Only after 4 points of movement, and alongside the tab's button, so clicks still select.
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { v in
                        offset = v.translation
                        TabDragCoordinator.shared.dragChanged(tab, in: model)
                    }
                    .onEnded { _ in
                        TabDragCoordinator.shared.dragEnded(tab, in: model)
                        offset = .zero
                    })
    }

    private var shape: AnyShape {
        if let cornerRadius { AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)) } else { AnyShape(Capsule()) }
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
                if model.dropHighlight == .group(group) {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
    }
}
