//
//  FloatingSessionsController.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import Observation
import SwiftUI

/// Shows and hides the floating sessions window as its setting changes, and
/// keeps it sized to its content where the user put it.
@MainActor
final class FloatingSessionsController: NSObject, NSWindowDelegate {

    private static let gap: CGFloat = 8
    private static let screenMargin: CGFloat = 16
    private static let fadedAlpha: CGFloat = 0.55

    private let board: OpenSessionBoard
    private let settings: AppSettings
    private let model: FloatingSessionsModel
    private let openInLupen: (String) -> Void
    private let frameAutosaveName: String?

    private var panel: FloatingPanel?
    private var card: FloatingPanel?
    private var listHeight: CGFloat = 0
    private var cardHeight: CGFloat = 0
    private var countsWidth: CGFloat = 0
    private var isPointerInside = false
    /// The frame the user left. Every other size is placed from here, so the
    /// window returns to its spot after it had to grow or shrink.
    private var home: NSRect?
    private var isApplyingFrame = false
    private var resize: (start: NSSize, proposed: NSSize)?
    private let listHint = ResizeHint()
    private let cardHint = ResizeHint()

    static let defaultFrameAutosaveName = "LupenFloatingSessions"

    init(
        board: OpenSessionBoard,
        settings: AppSettings,
        replies: SessionReplies,
        frameAutosaveName: String? = defaultFrameAutosaveName,
        openInLupen: @escaping (String) -> Void,
        openReplySettings: @escaping () -> Void = {}
    ) {
        self.board = board
        self.settings = settings
        self.model = FloatingSessionsModel(
            board: board, settings: settings, replies: replies, openReplySettings: openReplySettings
        )
        self.frameAutosaveName = frameAutosaveName
        self.openInLupen = openInLupen
        super.init()
    }

    func start() {
        withObservationTracking {
            _ = settings.floatingSessions
            _ = model.expandedEntry?.id
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.start() }
        }
        apply()
    }

    private func apply() {
        guard settings.floatingSessions.isShown else {
            card?.orderOut(nil)
            panel?.orderOut(nil)
            return
        }
        board.start()
        let panel = panel ?? makePanel()
        layoutPanel()
        if !panel.isVisible { panel.orderFrontRegardless() }
        updateCard()
        updateAlpha()
    }

    // MARK: - List

    private func makePanel() -> FloatingPanel {
        let width = settings.floatingSessions.size(of: listPane, contentHeight: 0).width
        let panel = FloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 120), title: "Floating Sessions"
        )
        let hosting = FloatingHostingView(rootView: FloatingSessionsView(
            model: model,
            resizeHint: listHint,
            onContentHeight: { [weak self] height in
                self?.listHeight = height
                self?.layoutPanel()
            },
            onCountsWidth: { [weak self] width in
                self?.countsWidth = width
                self?.layoutPanel()
            },
            onCountsClick: { [weak self] in
                guard let self, self.panel?.hasMovedSinceMouseDown == false else { return }
                self.model.isCollapsed = false
            },
            onOpenInLupen: { [weak self] in self?.openSession($0) },
            onHide: { [weak self] in self?.settings.floatingSessions.isShown = false }
        ))
        hosting.sizingOptions = []
        hosting.onPointerInside = { [weak self] in self?.pointerChanged($0) }
        hosting.resizeHint = listHint
        panel.contentView = hosting

        let saved = frameAutosaveName.flatMap { UserDefaults.standard.string(forKey: "NSWindow Frame \($0)") }
        let restored = frameAutosaveName.map { panel.setFrameUsingName($0) } ?? false
        if !restored, let visible = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(
                x: visible.maxX - width - Self.screenMargin, y: visible.maxY - Self.screenMargin
            ))
        }
        if let frameAutosaveName { panel.setFrameAutosaveName(frameAutosaveName) }
        // AppKit brings a restored window to the display that has the focus.
        if let frame = saved.flatMap({ Self.frame(saved: $0, on: NSScreen.screens.map(\.frame)) }) {
            panel.setFrame(frame, display: false)
        }
        home = panel.frame
        // Only now: AppKit reports a restored frame like one the user dragged.
        panel.delegate = self
        self.panel = panel
        return panel
    }

    /// - Parameter saved: `NSWindow.frameDescriptor`, the frame followed by its
    ///   screen.
    /// - Returns: nil when no screen covers the frame any more.
    static func frame(saved: String, on screens: [NSRect]) -> NSRect? {
        let numbers = saved.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 8 else { return nil }
        let frame = NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        return screens.contains { $0.contains(frame) } ? frame : nil
    }

    private func layoutPanel() {
        guard let panel, !panel.inLiveResize, let visible = visibleFrame(for: panel) else { return }
        if panel.isResizable == model.isCollapsed {
            if model.isCollapsed {
                panel.styleMask.remove(.resizable)
                // The box being typed in went away with the list.
                panel.giveBackKeyboard()
            } else {
                panel.styleMask.insert(.resizable)
            }
        }
        let size = model.isCollapsed
            ? NSSize(
                width: countsWidth > 0 ? countsWidth : panel.frame.width,
                height: FloatingSessionsMetrics.headerHeight
            )
            : settings.floatingSessions.size(of: listPane, contentHeight: contentHeight(of: listPane))
        let frame = Self.frame(from: home ?? panel.frame, size: size, in: visible).integral
        if frame != panel.frame { setFrame(frame, of: panel) }
        layoutCard()
    }

    /// Keeps the top edge and the side nearer the screen edge in place, so the
    /// window grows towards the middle of the screen.
    static func frame(from home: NSRect, size: NSSize, in visible: NSRect) -> NSRect {
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = home.midX > visible.midX ? home.maxX - width : home.minX
        return NSRect(
            x: min(max(x, visible.minX), visible.maxX - width),
            y: min(max(home.maxY - height, visible.minY), visible.maxY - height),
            width: width,
            height: height
        )
    }

    private var listPane: FloatingSessionsPrefs.Pane { .list(model.level) }

    private func contentHeight(of pane: FloatingSessionsPrefs.Pane) -> CGFloat {
        switch pane {
        case .list: FloatingSessionsMetrics.headerHeight + max(listHeight, 24)
        case .card: max(cardHeight, 60)
        }
    }

    private func visibleFrame(for window: NSWindow) -> NSRect? {
        (window.screen ?? NSScreen.main)?.visibleFrame
    }

    // MARK: - Card

    private func updateCard() {
        guard let panel, model.level == .status, model.expandedEntry != nil else {
            if let card {
                panel?.removeChildWindow(card)
                card.orderOut(nil)
            }
            return
        }
        let card = card ?? makeCard()
        layoutCard()
        if card.parent == nil { panel.addChildWindow(card, ordered: .above) }
    }

    private func makeCard() -> FloatingPanel {
        let card = FloatingPanel(
            contentRect: NSRect(
                x: 0, y: 0,
                width: settings.floatingSessions.size(of: .card, contentHeight: 0).width, height: 200
            ),
            title: "Session"
        )
        let hosting = FloatingHostingView(rootView: FloatingSessionCard(
            model: model,
            resizeHint: cardHint,
            onContentHeight: { [weak self] height in
                self?.cardHeight = height
                self?.layoutCard()
            },
            onOpenInLupen: { [weak self] in self?.openSession($0) }
        ))
        hosting.sizingOptions = []
        hosting.onPointerInside = { [weak self] in self?.pointerChanged($0) }
        hosting.resizeHint = cardHint
        card.contentView = hosting
        card.delegate = self
        self.card = card
        return card
    }

    private func layoutCard() {
        guard let panel, let card, !card.inLiveResize, let visible = visibleFrame(for: panel) else { return }
        let frame = Self.cardFrame(
            beside: panel.frame,
            size: settings.floatingSessions.size(of: .card, contentHeight: contentHeight(of: .card)),
            in: visible
        ).integral
        if frame != card.frame { setFrame(frame, of: card) }
    }

    /// Setting a frame can lay out the content, which may set another one.
    private func setFrame(_ frame: NSRect, of window: NSWindow) {
        let wasApplyingFrame = isApplyingFrame
        isApplyingFrame = true
        window.setFrame(frame, display: true)
        isApplyingFrame = wasApplyingFrame
        window.invalidateShadow()
    }

    static func cardFrame(beside list: NSRect, size: NSSize, in visible: NSRect) -> NSRect {
        let height = min(size.height, visible.height)
        let width = min(size.width, max(list.minX - visible.minX, visible.maxX - list.maxX) - gap)
        let left = list.minX - gap - width
        let right = list.maxX + gap
        let prefersLeft = list.midX > visible.midX
        let x = prefersLeft && left >= visible.minX || right + width > visible.maxX ? left : right
        return NSRect(
            x: max(x, visible.minX),
            y: min(max(list.maxY - height, visible.minY), visible.maxY - height),
            width: width,
            height: height
        )
    }

    // MARK: - Pointer

    private func pointerChanged(_ isInside: Bool) {
        isPointerInside = isInside
        model.pointerChanged(isInside: isInside)
        updateAlpha()
    }

    private func updateAlpha() {
        let isTyping = panel?.isKeyWindow == true || card?.isKeyWindow == true
        let isFaded = settings.floatingSessions.fadesWhenPointerIsAway
            && !isPointerInside && !isTyping && model.expandedId == nil
        for window in [panel, card].compactMap(\.self) {
            window.animator().alphaValue = isFaded ? Self.fadedAlpha : 1
        }
    }

    private func openSession(_ rawId: String) {
        openInLupen(ProviderScopedID(provider: .claudeCode, rawSessionId: rawId).value)
    }

    // MARK: - NSWindowDelegate

    func windowDidMove(_ notification: Notification) {
        guard !isApplyingFrame, let panel, notification.object as? NSWindow === panel else { return }
        home = panel.frame
        layoutCard()
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard !isApplyingFrame, let panel, notification.object as? NSWindow === panel else { return }
        home = panel.frame
        layoutPanel()
    }

    /// AppKit asks only while an edge is dragged, not for `setFrame`.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let pane = pane(of: sender)
        resize = (start: resize?.start ?? sender.frame.size, proposed: frameSize)
        let size = FloatingSessionsPrefs.limited(frameSize, of: pane, contentHeight: contentHeight(of: pane))
        showLimit(proposed: frameSize, limited: size, on: sender === card ? cardHint : listHint)
        return size
    }

    /// Only for the edges that are dragged: a new width changes the height too.
    private func showLimit(proposed: NSSize, limited: NSSize, on hint: ResizeHint) {
        let stopsWidth = !hint.edges.isDisjoint(with: .horizontal) && proposed.width != limited.width
        let stopsHeight = !hint.edges.isDisjoint(with: .vertical) && proposed.height != limited.height
        hint.dragged(isAtLimit: stopsWidth || stopsHeight)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isApplyingFrame, let window = notification.object as? NSWindow else { return }
        if window.inLiveResize {
            if window === panel { layoutCard() }
        } else {
            finishResize(of: window)
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        finishResize(of: window)
    }

    private func finishResize(of window: NSWindow) {
        guard let resize else { return }
        self.resize = nil
        // The counts alone have no size to remember.
        guard window !== panel || !model.isCollapsed else { return }
        let pane = pane(of: window)
        var size = window.frame.size
        // A new width wraps the text differently, which may move the bottom
        // edge although only a side was dragged.
        if resize.proposed.height == resize.start.height { size.height = resize.start.height }
        if window === panel { home = window.frame }
        settings.floatingSessions.resize(
            pane, from: resize.start, to: size, contentHeight: contentHeight(of: pane)
        )
        layoutPanel()
    }

    private func pane(of window: NSWindow) -> FloatingSessionsPrefs.Pane {
        window === card ? .card : listPane
    }
}
