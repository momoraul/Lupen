//
//  FloatingSessionsMetrics.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import CoreGraphics

enum FloatingSessionsMetrics {
    static let headerHeight: CGFloat = 28
    static let cornerRadius: CGFloat = 11
}

extension FloatingSessionsPrefs.Pane {
    var minSize: CGSize {
        switch self {
        case .list(.status): CGSize(width: 120, height: 64)
        case .list(.line): CGSize(width: 220, height: 64)
        case .list(.detail): CGSize(width: 280, height: 64)
        case .card: CGSize(width: 260, height: 120)
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .list(.status): 186
        case .list(.line): 336
        case .list(.detail): 408
        case .card: 348
        }
    }

    var defaultMaxHeight: CGFloat {
        switch self {
        case .list(.status), .list(.line): 620
        case .list(.detail): 640
        case .card: 420
        }
    }
}

extension FloatingSessionsPrefs {

    /// - Parameter contentHeight: of everything the window could show.
    func size(of pane: Pane, contentHeight: CGFloat) -> CGSize {
        CGSize(
            width: max(self[pane].width ?? pane.defaultWidth, pane.minSize.width),
            height: min(contentHeight, max(self[pane].maxHeight ?? pane.defaultMaxHeight, pane.minSize.height))
        )
    }

    /// Where an edge stops while it is dragged. Past the end of the content
    /// there would only be empty space over other apps.
    static func limited(_ size: CGSize, of pane: Pane, contentHeight: CGFloat) -> CGSize {
        CGSize(
            width: max(size.width, pane.minSize.width),
            height: min(max(size.height, pane.minSize.height), contentHeight)
        )
    }

    /// Remembers what the user dragged, each direction on its own.
    mutating func resize(_ pane: Pane, from old: CGSize, to new: CGSize, contentHeight: CGFloat) {
        if new.width != old.width { self[pane].width = new.width }
        guard new.height != old.height else { return }
        // Dragged open to the end: keep showing everything when more is added.
        let showsAll = new.height >= contentHeight
        self[pane].maxHeight = showsAll && new.height <= pane.defaultMaxHeight ? nil : new.height
    }
}
