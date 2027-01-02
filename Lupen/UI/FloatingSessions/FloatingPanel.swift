//
//  FloatingPanel.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import SwiftUI

/// Panel that stays above other apps' windows without taking their keyboard:
/// clicking it activates nothing, and only its text box asks for key focus.
final class FloatingPanel: NSPanel {

    init(contentRect: NSRect, title: String) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: true
        )
        self.title = title
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isExcludedFromWindowsMenu = true
        allowsToolTipsWhenApplicationIsInactive = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private var originAtMouseDown: NSPoint?

    /// Seen from inside, dragging the window looks like a click: the pointer
    /// never leaves its place in it.
    var hasMovedSinceMouseDown: Bool { originAtMouseDown.map { $0 != frame.origin } ?? false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { originAtMouseDown = frame.origin }
        super.sendEvent(event)
    }

    private var refusesKey = false

    /// AppKit makes a window key right after its edge was dragged, whatever
    /// `becomesKeyOnlyIfNeeded` says.
    fileprivate func resizeEnded() {
        refusesKey = true
        DispatchQueue.main.async { self.refusesKey = false }
    }

    override func makeKey() {
        guard !refusesKey else { return }
        super.makeKey()
    }

    /// AppKit hands key focus back to the previous window only when the key
    /// window leaves the screen.
    func giveBackKeyboard() {
        makeFirstResponder(nil)
        guard isKeyWindow else { return }
        orderOut(nil)
        orderFrontRegardless()
        parent?.orderFrontRegardless()
    }
}

/// Reacts to the first click even though the app is not active, and reports
/// whether the pointer is over it, and over which edge.
final class FloatingHostingView<Content: View>: NSHostingView<Content> {

    var onPointerInside: ((Bool) -> Void)?
    var resizeHint: ResizeHint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?[Self.areaKey] != nil {
            removeTrackingArea(area)
        }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: [Self.areaKey: true]
        ))
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        (window as? FloatingPanel)?.resizeEnded()
        resizeHint?.dragEnded()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateResizeHint(at: event)
    }

    private func updateResizeHint(at event: NSEvent) {
        guard let resizeHint, let window else { return }
        guard window.isResizable else { return resizeHint.pointerLeft() }
        resizeHint.pointerMoved(to: convert(event.locationInWindow, from: nil), in: bounds.size)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard event.trackingArea?.userInfo?[Self.areaKey] != nil else { return }
        onPointerInside?(true)
        updateResizeHint(at: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard event.trackingArea?.userInfo?[Self.areaKey] != nil else { return }
        onPointerInside?(false)
        // The pointer outruns the edge it drags.
        if !inLiveResize { resizeHint?.pointerLeft() }
    }

    private static var areaKey: String { "FloatingHostingView.pointer" }
}
