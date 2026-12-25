//
//  NSWindow+RestoreFrame.swift
//  Lupen
//
//  Created by jaden on 2026/12/25.
//

import AppKit

extension NSWindow {
    /// Puts the window where it was left, and remembers where it goes from now
    /// on. To be called once the content is set, which resizes the window, and
    /// once an `NSWindowController` has the window, which clears the name.
    ///
    /// - Parameter autosaveName: nil neither restores nor remembers.
    /// - Returns: false when nothing was saved under that name.
    func restoreFrame(autosaveName: String?) -> Bool {
        guard let autosaveName else { return false }
        let saved = UserDefaults.standard.string(forKey: "NSWindow Frame \(autosaveName)")
        // Without `force`, a window that cannot be resized may stay on a display
        // that is gone.
        let isRestored = setFrameUsingName(autosaveName, force: true)
        setFrameAutosaveName(autosaveName)
        // AppKit brings a restored window to the display that has the focus,
        // and shrinks it to fit there. A toolbar is left out of the saved height,
        // which only AppKit makes up for.
        if toolbar == nil, let frame = saved.flatMap({ Self.frame(saved: $0, on: NSScreen.screens.map(\.frame)) }) {
            setFrame(frame, display: false)
        }
        return isRestored
    }

    /// - Parameter saved: `NSWindow.frameDescriptor`, the frame followed by the
    ///   visible part of its screen.
    /// - Returns: nil when that screen is gone and no other covers the frame.
    static func frame(saved: String, on screens: [NSRect]) -> NSRect? {
        let numbers = saved.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 8 else { return nil }
        let frame = NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let screen = NSRect(x: numbers[4], y: numbers[5], width: numbers[6], height: numbers[7])
        return screens.contains { $0.contains(frame) || $0.contains(screen) } ? frame : nil
    }
}
