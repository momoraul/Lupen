//
//  DashboardPaneMode.swift
//  Lupen
//
//  Created by jaden on 2026/12/24.
//

import AppKit

/// What the dashboard's right pane shows. Starts on Turns, then remembers the
/// last choice.
enum DashboardPaneMode: String, CaseIterable {
    case overview
    case turns

    private static let defaultsKey = "Lupen.DashboardPaneMode"

    static func stored(in defaults: UserDefaults) -> DashboardPaneMode {
        defaults.string(forKey: defaultsKey).flatMap(DashboardPaneMode.init) ?? .turns
    }

    func store(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .turns: "Turns"
        }
    }
}

/// `Overview | Turns` at the trailing end of the title bar. An accessory, not
/// a toolbar item: release builds have no toolbar.
final class DashboardPaneModeAccessory: NSTitlebarAccessoryViewController {

    private let control = NSSegmentedControl()
    private let onSelect: (DashboardPaneMode) -> Void

    var mode: DashboardPaneMode {
        didSet { selectCurrentMode() }
    }

    init(mode: DashboardPaneMode, onSelect: @escaping (DashboardPaneMode) -> Void) {
        self.mode = mode
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        control.segmentCount = DashboardPaneMode.allCases.count
        for (index, mode) in DashboardPaneMode.allCases.enumerated() {
            control.setLabel(mode.title, forSegment: index)
        }
        control.trackingMode = .selectOne
        control.controlSize = .small
        control.target = self
        control.action = #selector(modeSelected)
        control.setAccessibilityLabel("Session view")
        control.toolTip = "Overview shows where the session stands. Turns lists every turn with its cost."
        control.sizeToFit()

        let container = NSView(frame: NSRect(
            x: 0, y: 0, width: control.frame.width + 16, height: control.frame.height + 8
        ))
        control.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(control)
        NSLayoutConstraint.activate([
            control.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            control.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
        ])
        view = container
        selectCurrentMode()
    }

    private func selectCurrentMode() {
        control.selectedSegment = DashboardPaneMode.allCases.firstIndex(of: mode) ?? 0
    }

    @objc private func modeSelected() {
        guard DashboardPaneMode.allCases.indices.contains(control.selectedSegment) else { return }
        onSelect(DashboardPaneMode.allCases[control.selectedSegment])
    }
}
