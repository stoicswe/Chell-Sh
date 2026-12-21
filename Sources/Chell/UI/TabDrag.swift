import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A Chell tab being dragged. Only Chell's own tab bars accept it, so a tab dropped on a
    /// terminal (which accepts text and files) never pastes anything.
    static let chellTab = UTType(exportedAs: "sh.chell.tab")
}

/// Tracks the tab being dragged. Drags stay inside this process, so drop targets read the
/// tab from here; a drag released outside every Chell window detaches the tab.
@MainActor
final class TabDragCoordinator {
    static let shared = TabDragCoordinator()

    private(set) var draggingID: UUID?
    private var timer: Timer?
    /// Opens the tab in a new window with its top-left near the given screen point.
    var onDetach: (UUID, NSPoint) -> Void = { _, _ in }

    func itemProvider(for id: UUID) -> NSItemProvider {
        begin(id)
        let p = NSItemProvider()
        p.registerDataRepresentation(forTypeIdentifier: UTType.chellTab.identifier, visibility: .ownProcess) { done in
            done(Data(id.uuidString.utf8), nil)
            return nil
        }
        p.suggestedName = "Tab"
        return p
    }

    /// A drop target took the dragged tab; returns its id.
    func take() -> UUID? {
        defer { draggingID = nil }
        return draggingID
    }

    private func begin(_ id: UUID) {
        draggingID = id
        timer?.invalidate()
        // The drag session belongs to SwiftUI, so watch for the button release instead.
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func poll() {
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        timer?.invalidate()
        timer = nil
        let point = NSEvent.mouseLocation
        // Give a drop target time to claim the tab first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, let id = self.draggingID else { return }
            self.draggingID = nil
            if !TabDragCoordinator.isOverChellWindow(point) { self.onDetach(id, point) }
        }
    }

    static func isOverChellWindow(_ point: NSPoint) -> Bool {
        NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.frame.contains(point) }
    }
}

/// Makes a tab draggable and a drop target for other tabs.
struct TabDragModifier: ViewModifier {
    let tab: TerminalSession
    @Bindable var model: WindowModel
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onDrag { TabDragCoordinator.shared.itemProvider(for: tab.id) }
            .onDrop(of: [.chellTab], isTargeted: $targeted) { _ in
                guard let id = TabDragCoordinator.shared.take(), id != tab.id else { return false }
                model.onDropTab(id, tab)
                return true
            }
            .overlay {
                if targeted { Capsule().stroke(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false) }
            }
    }
}

/// A drop target that moves the dragged tab into a group, or out of all groups when `group` is nil.
struct GroupDropModifier: ViewModifier {
    let group: String?
    @Bindable var model: WindowModel
    var cornerRadius: CGFloat = 12
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.chellTab], isTargeted: $targeted) { _ in
                guard let id = TabDragCoordinator.shared.take() else { return false }
                model.onDropOnGroup(id, group)
                return true
            }
            .overlay {
                if targeted, group != nil {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.accentColor, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
    }
}
