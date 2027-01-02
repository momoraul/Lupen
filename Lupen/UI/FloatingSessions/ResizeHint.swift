//
//  ResizeHint.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import SwiftUI

/// Lights up the edge of a floating window that a drag would move.
///
/// macOS shows its resize pointers only over windows of the active app, which
/// Lupen is not while its floating window is in use. `NSCursor.set()` is
/// ignored there too, so the window has to say it by itself.
@MainActor
@Observable
final class ResizeHint {

    /// Empty while the pointer is elsewhere.
    private(set) var edges: Edge.Set = []
    /// Dragged as far as the window goes.
    private(set) var isAtLimit = false

    func pointerMoved(to point: CGPoint, in size: CGSize) {
        show(Self.edges(at: point, in: size))
    }

    func pointerLeft() { show([]) }

    func dragged(isAtLimit: Bool) {
        if self.isAtLimit != isAtLimit { self.isAtLimit = isAtLimit }
    }

    func dragEnded() {
        dragged(isAtLimit: false)
        show([])
    }

    private func show(_ edges: Edge.Set) {
        if self.edges != edges { self.edges = edges }
    }

    /// Where AppKit starts a resize in a borderless window: measured, not
    /// documented.
    static let thickness: CGFloat = 3
    private static let cornerSize: CGFloat = 12
    private static let bottomTrailingCornerSize: CGFloat = 15

    /// - Parameter point: from the top left of the window.
    static func edges(at point: CGPoint, in size: CGSize) -> Edge.Set {
        guard CGRect(origin: .zero, size: size).contains(point) else { return [] }
        let fromTrailing = size.width - point.x
        let fromBottom = size.height - point.y
        let isAtBottomTrailing = fromTrailing <= bottomTrailingCornerSize && fromBottom <= bottomTrailingCornerSize
        let corner = isAtBottomTrailing ? bottomTrailingCornerSize : cornerSize

        let vertical: Edge.Set = point.y <= corner ? .top : fromBottom <= corner ? .bottom : []
        let horizontal: Edge.Set = point.x <= corner ? .leading : fromTrailing <= corner ? .trailing : []
        if !vertical.isEmpty, !horizontal.isEmpty { return vertical.union(horizontal) }

        if point.y <= thickness { return .top }
        if fromBottom <= thickness { return .bottom }
        if point.x <= thickness { return .leading }
        if fromTrailing <= thickness { return .trailing }
        return []
    }
}

/// The outline of the window, seen only along the edges in question.
struct ResizeHintOutline: View {
    let hint: ResizeHint

    /// What is drawn while it fades out.
    @State private var lastEdges: Edge.Set = []

    private var isShown: Bool { !hint.edges.isEmpty }

    var body: some View {
        RoundedRectangle(cornerRadius: FloatingSessionsMetrics.cornerRadius, style: .continuous)
            .strokeBorder(
                hint.isAtLimit ? Color(nsColor: .tertiaryLabelColor) : Color.accentColor,
                lineWidth: ResizeHint.thickness
            )
            .mask { ResizeHintMask(edges: isShown ? hint.edges : lastEdges) }
            .opacity(isShown ? 1 : 0)
            // A pointer that only passes over the edge should not flash it.
            .animation(.easeOut(duration: 0.12).delay(isShown ? 0.08 : 0), value: isShown)
            .onChange(of: hint.edges) { _, edges in
                if !edges.isEmpty { lastEdges = edges }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct ResizeHintMask: Shape {
    let edges: Edge.Set

    /// How far the light goes around a corner that is held.
    private static let cornerLength: CGFloat = 32

    func path(in rect: CGRect) -> Path {
        let radius = FloatingSessionsMetrics.cornerRadius
        let isVertical = !edges.isDisjoint(with: .vertical)
        let isHorizontal = !edges.isDisjoint(with: .horizontal)
        let width = isVertical && isHorizontal ? Self.cornerLength : isVertical ? rect.width - 2 * radius : radius
        let height = isVertical && isHorizontal ? Self.cornerLength : isHorizontal ? rect.height - 2 * radius : radius
        let x = edges.contains(.leading) ? 0 : edges.contains(.trailing) ? rect.width - width : radius
        let y = edges.contains(.top) ? 0 : edges.contains(.bottom) ? rect.height - height : radius
        return Path(CGRect(x: x, y: y, width: width, height: height))
    }
}
