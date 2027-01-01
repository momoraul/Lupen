//
//  SessionStateGlyph.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit
import SwiftUI

extension Color {
    private static func adaptive(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
                green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    @MainActor static func session(_ state: SessionOverview.State) -> Color {
        Color(nsColor: SessionOverviewWording.stateColor(state))
    }

    static let sessionWaitingFill = adaptive(light: 0xFDEBC8, dark: 0x4A3512)
    static let floatingBackground = adaptive(light: 0xFFFFFF, dark: 0x232423)
    static let floatingCard = adaptive(light: 0xF4F5F3, dark: 0x2C2E2C)
    static let floatingGlyphText = adaptive(light: 0xFFFFFF, dark: 0x1B1200)
}

/// State as a shape as well as a colour, so it reads without either.
struct SessionStateGlyph: View {
    let state: SessionOverview.State
    /// Next to a count of zero. Colour and motion are for sessions that exist.
    var isEmpty = false
    var isSeen = false

    var body: some View {
        Group {
            switch state {
            case .working where isEmpty:
                outline
            case .waiting where isEmpty:
                symbol("!", size: 9).foregroundStyle(.secondary).overlay(outline)
            case .working:
                WorkingRing()
            case .waiting where isSeen:
                symbol("!", size: 10).foregroundStyle(Color.session(.waiting))
                    .overlay(Circle().strokeBorder(Color.session(.waiting).opacity(0.55), lineWidth: 1.25))
            case .waiting:
                symbol("!", size: 10).foregroundStyle(Color.floatingGlyphText)
                    .background(Circle().fill(Color.session(.waiting)))
            case .stopped:
                symbol("–", size: 10).foregroundStyle(Color.floatingGlyphText)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.session(.stopped)))
            case .done:
                symbol("✓", size: 9).foregroundStyle(.secondary).overlay(outline)
            }
        }
        .frame(width: 14, height: 14)
        .accessibilityLabel(isSeen ? "Waiting, seen" : SessionOverviewWording.stateName(state))
    }

    private var outline: some View {
        Circle().strokeBorder(.secondary, lineWidth: 1.5)
    }

    private func symbol(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .heavy))
            .frame(width: 14, height: 14)
    }
}

/// Spins in the render server. A SwiftUI animation would redraw in this
/// process for as long as a session works, and this window is always up.
private struct WorkingRing: NSViewRepresentable {
    func makeNSView(context: Context) -> RingView { RingView() }
    func updateNSView(_ view: RingView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RingView, context: Context) -> CGSize? {
        CGSize(width: 14, height: 14)
    }

    final class RingView: NSView {
        private let ring = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            ring.fillColor = nil
            ring.lineWidth = 2.5
            ring.lineCap = .round
            ring.path = CGPath(ellipseIn: CGRect(x: 1.5, y: 1.5, width: 11, height: 11), transform: nil)
            ring.strokeEnd = 0.75
            ring.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
            layer?.addSublayer(ring)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            ring.strokeColor = SessionOverviewWording.stateColor(.working).cgColor
        }

        override func layout() {
            super.layout()
            ring.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            ring.removeAllAnimations()
            guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 1.2
            spin.repeatCount = .infinity
            spin.isRemovedOnCompletion = false
            spin.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 24)
            ring.add(spin, forKey: "spin")
        }
    }
}
