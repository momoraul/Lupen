import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Cost Reports window. Tabs (Overview / Projects / Skills / Models /
/// Hours) share a date-range filter. `ReportsModel` reads the rollups again
/// when the index changes.
///
/// Each tab keeps its own sort state so switching tabs doesn't reset
/// the user's choice on the others. The Primary model column is
/// intentionally non-sortable — `Optional<String>` isn't directly
/// `Comparable` and the sort order there rarely matters to users.
@MainActor
struct ReportsView: View {

    let store: AppStateStore
    let model: ReportsModel
    /// Optional so tests and constrained host paths (e.g. opening
    /// Reports before the statusline tap is wired) still work — Hours
    /// just renders an empty 24-bucket strip when nil.
    var sampleStore: RateLimitSampleStore?
    let onDismiss: () -> Void

    @State private var selectedTab: Tab = .overview
    /// Composition lens, owned here so the footer + CSV export track what the
    /// (internally-toggled) `CompositionView` is showing.
    @State private var compositionMode: CompositionView.Mode = .cost
    @State private var dateRange: DateRangeOption = .allTime
    /// Overview-only bucket size (Day / Week / Month). Independent of the
    /// date range so the user can view, say, "All time" by month. Ignored
    /// for sub-day ranges (Today / Yesterday / Last 24h), which force an
    /// hourly chart.
    @State private var overviewPeriod: OverviewPeriod = .day
    /// From/To for the `.custom` range. Default to the last 30 days so the
    /// pickers open on a sensible non-empty window.
    @State private var customFrom: Date =
        Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    @State private var customTo: Date = Date()
    /// Whether the date-range popover (presets + custom From/To) is open.
    @State private var showRangePopover: Bool = false
    /// Bumped on every local-day rollover, so that "Today" / "Yesterday" are
    /// read again when the day changes while the window is open.
    @State private var midnightVersion: Int = 0

    // Default cost DESC — mirrors `CostAnalyzer`'s default return order.
    @State private var projectSort: [KeyPathComparator<CostAnalyzer.ProjectSummary>] = [
        KeyPathComparator(\.totalCost.totalCostUSD, order: .reverse)
    ]
    @State private var skillSort: [KeyPathComparator<CostAnalyzer.SkillSummary>] = [
        KeyPathComparator(\.totalCost.totalCostUSD, order: .reverse)
    ]
    @State private var modelSort: [KeyPathComparator<CostAnalyzer.ModelSummary>] = [
        KeyPathComparator(\.totalCost.totalCostUSD, order: .reverse)
    ]

    // MARK: - Derived data

    private var query: ReportsQuery {
        ReportsQuery(
            index: (store.sqliteConversationSource?.store).map(ObjectIdentifier.init),
            provider: store.activeProvider, tab: selectedTab, dateRange: dateRange,
            customFrom: customFrom, customTo: customTo, period: overviewPeriod, day: midnightVersion
        )
    }

    private struct LoadKey: Equatable {
        let query: ReportsQuery
        /// Changes when imports land.
        let generation: Int
    }

    private var activeProvider: ProviderKind {
        store.activeProvider
    }

    private var activeProviderName: String {
        activeProvider.descriptor.displayName
    }

    private var activeSampleStore: RateLimitSampleStore? {
        activeProvider == .claudeCode ? sampleStore : nil
    }

    /// Something else was picked than what is on screen.
    private var isBehind: Bool { model.report?.query != query }

    private var skillCommandPrefix: String {
        ReportsSkillMetrics.commandPrefix(for: activeProvider)
    }

    // MARK: - Body

    var body: some View {
        Group {
            if model.isWindowOpen {
                window
            } else {
                Color.clear
            }
        }
        // ideal 920×600 fits the Overview cards in one row plus the hero
        // chart; smaller sizes fall back to a ScrollView.
        .frame(minWidth: 680, idealWidth: 920, minHeight: 480, idealHeight: 600)
    }

    private var window: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
            Divider()
            content
                .opacity(isBehind && model.report != nil ? 0.4 : 1)
                // Most reports are there before this starts.
                .animation(isBehind ? .easeOut(duration: 0.15).delay(0.2) : nil, value: isBehind)
            Divider()
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: WallClockCoordinator.wallClockTick)
        ) { note in
            if note.wallClockDidCrossMidnight {
                midnightVersion &+= 1
            }
        }
        .onChange(
            of: LoadKey(query: query, generation: store.sqliteConversationGeneration), initial: true
        ) { _, key in
            model.load(key.query, from: store.sqliteConversationSource?.store)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(activeProviderName) Reports")
                .font(.system(size: 16, weight: .semibold))

            ReportsCoverageNote(store: store)

            HStack(spacing: 12) {
                Picker("Tab", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()

                Spacer()

                if selectedTab == .overview {
                    overviewPeriodPicker
                }
                dateRangeButton
            }
        }
    }

    /// Day / Week / Month bucket selector for the Overview chart. Disabled
    /// (kept in place to avoid layout jumps) for sub-day ranges, where the
    /// chart is locked to hourly.
    private var overviewPeriodPicker: some View {
        Picker("Period", selection: $overviewPeriod) {
            ForEach(OverviewPeriod.allCases) { period in
                Text(period.title).tag(period)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .disabled(query.isHourly)
        .help(query.isHourly
              ? "Hourly view is shown for sub-day ranges"
              : "Bucket the Overview by day, week, or month")
    }

    /// Single date-range control: a button labelled with the active range
    /// that opens a popover holding the presets + (for Custom) the From/To
    /// pickers. Keeps the toolbar to one compact control — the standard
    /// dashboard pattern, and consistent with the sidebar's filter popover.
    private var dateRangeButton: some View {
        Button {
            showRangePopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Text(query.rangeLabel)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .popover(isPresented: $showRangePopover, arrowEdge: .bottom) {
            dateRangePopover
        }
    }

    private var dateRangePopover: some View {
        Form {
            Picker("Range", selection: $dateRange) {
                ForEach(DateRangeOption.allCases) { opt in
                    Text(opt.title).tag(opt)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .onChange(of: dateRange) { _, new in
                // A concrete preset answers the question — close. Custom
                // keeps the popover open so the user can pick From/To.
                if new != .custom { showRangePopover = false }
            }

            if dateRange == .custom {
                Section {
                    DatePicker("From", selection: $customFrom, displayedComponents: .date)
                    DatePicker("To", selection: $customTo, displayedComponents: .date)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 240, idealWidth: 250)
        .frame(maxHeight: 480)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let report = model.report {
            switch report.query.tab {
            case .overview:
                TimelineOverviewView(
                    buckets: report.timeline,
                    rangeLabel: report.query.rangeLabel,
                    granularity: report.query.granularity
                )
            case .projects:
                projectsTable(report.projects.sorted(using: projectSort))
            case .skills:
                skillsTable(report.skills.sorted(using: skillSort))
            case .models:
                modelsTable(report.models.sorted(using: modelSort))
            case .composition:
                compositionTab(report)
            case .hours:
                hoursTab(report)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func compositionTab(_ report: Report) -> some View {
        if let result = report.composition, result.hasData {
            CompositionView(
                result: result,
                topToolOutputs: report.topToolOutputs,
                initialMode: compositionMode,
                onModeChange: { compositionMode = $0 }
            )
        } else {
            emptyState(
                title: "No composition data",
                subtitle: "No \(activeProviderName) billable requests match the selected date range."
            )
        }
    }

    private func hoursTab(_ report: Report) -> some View {
        let timeZone = TimeZone.current
        let samples = activeSampleStore?.samples ?? []
        let costs = report.hourlyCosts.map { ($0.timestamp, $0.costUSD) }
        // Time series for the chart — 168 chronological hour bars
        // ending at the current hour. Empty hours stay blank so the
        // user sees their actual usage rhythm against real time.
        let timeSeriesBuckets = HourlyEfficiencyAggregator.aggregateTimeSeries(
            samples: samples,
            requestsWithCost: costs,
            now: Date(),
            windowHours: Report.hoursWindowDays * 24,
            timeZone: timeZone
        )
        // Hour-of-day rollup for the anomaly callouts — different
        // question from the chart ("which hour-of-day is tight on
        // average?" vs "when did I work this week?").
        let hourOfDayBuckets = HourlyEfficiencyAggregator.aggregate(
            samples: samples,
            requestsWithCost: costs,
            now: Date(),
            windowDays: Report.hoursWindowDays,
            timeZone: timeZone
        )
        return HourlyEfficiencyView(
            buckets: timeSeriesBuckets,
            anomalies: HourlyAnomalyDetector.detect(buckets: hourOfDayBuckets),
            dataSourceLine: hoursDataSourceLine,
            timeZone: timeZone,
            windowDays: Report.hoursWindowDays
        )
    }

    private var hoursDataSourceLine: String {
        guard activeProvider == .claudeCode else {
            return "Hourly statusline data is available for Claude Code only."
        }
        if let store = activeSampleStore {
            let n = store.samples.count
            if n == 0 {
                return "No samples yet — Connect Lupen to Claude Code statusline in Settings."
            }
            return "Source: ✓ statusline · \(n) samples in 14 days"
        } else {
            return "Statusline not connected — Connect in Settings for accurate data."
        }
    }

    @ViewBuilder
    private func projectsTable(_ rows: [CostAnalyzer.ProjectSummary]) -> some View {
        if rows.isEmpty {
            emptyState(
                title: "No project data",
                subtitle: "No \(activeProviderName) sessions match the selected date range."
            )
        } else {
            Table(rows, sortOrder: $projectSort) {
                TableColumn("Project", value: \.projectLabel) { row in
                    Text(row.projectLabel)
                        .font(.system(size: 12, weight: .medium))
                }
                TableColumn("Sessions", value: \.sessionCount) { row in
                    Text("\(row.sessionCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .width(min: 64, ideal: 80, max: 100)
                TableColumn("Primary model") { row in
                    Text(row.primaryModel.map(ModelNameFormatter.short(_:))
                         ?? "—")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .width(min: 110, ideal: 140)
                TableColumn("Cost", value: \.totalCost.totalCostUSD) { row in
                    Text(formatUSD(row.totalCost.totalCostUSD))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .width(min: 80, ideal: 100)
            }
        }
    }

    @ViewBuilder
    private func skillsTable(_ rows: [CostAnalyzer.SkillSummary]) -> some View {
        if rows.isEmpty {
            emptyState(
                title: "No skill invocations",
                subtitle: "No \(activeProviderName) skill commands ran in the selected date range."
            )
        } else {
            Table(rows, sortOrder: $skillSort) {
                TableColumn("Skill", value: \.skillName) { row in
                    HStack(spacing: 4) {
                        Text(skillCommandPrefix)
                            .foregroundStyle(.secondary)
                        Text(row.skillName)
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                TableColumn("Invocations", value: \.invocationCount) { row in
                    Text("\(row.invocationCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 100, max: 120)
                TableColumn("Avg / call", value: \.avgCostPerInvocation) { row in
                    Text(formatUSD(row.avgCostPerInvocation))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 100)
                TableColumn("Primary model") { row in
                    Text(row.primaryModel.map(ModelNameFormatter.short(_:))
                         ?? "—")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .width(min: 110, ideal: 140)
                TableColumn("Total", value: \.totalCost.totalCostUSD) { row in
                    Text(formatUSD(row.totalCost.totalCostUSD))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .width(min: 80, ideal: 100)
            }
        }
    }

    @ViewBuilder
    private func modelsTable(_ rows: [CostAnalyzer.ModelSummary]) -> some View {
        if rows.isEmpty {
            emptyState(
                title: "No model usage",
                subtitle: "No \(activeProviderName) billable requests match the selected date range."
            )
        } else {
            Table(rows, sortOrder: $modelSort) {
                TableColumn("Model", value: \.modelName) { row in
                    Text(ModelNameFormatter.short(row.modelName))
                        .font(.system(size: 12, weight: .medium))
                }
                TableColumn("Requests", value: \.usageCount) { row in
                    Text("\(row.usageCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .width(min: 72, ideal: 90, max: 110)
                if activeProvider == .claudeCode {
                    TableColumn("Fast", value: \.fastCount) { row in
                        if row.fastCount > 0 {
                            Text("\(row.fastCount)")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.orange)
                        } else {
                            Text("—").foregroundStyle(.tertiary)
                        }
                    }
                    .width(min: 52, ideal: 64, max: 80)
                }
                TableColumn("Avg / req", value: \.avgCostPerRequest) { row in
                    Text(formatUSD(row.avgCostPerRequest))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 100)
                TableColumn("Total", value: \.totalCost.totalCostUSD) { row in
                    Text(formatUSD(row.totalCost.totalCostUSD))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                .width(min: 80, ideal: 100)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Text(totalsLine)
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            Button("Export CSV…") { exportCurrentTabAsCSV() }
                .disabled(isExportDisabled)
            Button("Close") { onDismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    /// Footer totals — tab-specific so switching tabs swaps the summary
    /// unit (sessions vs skill invocations vs requests) rather than
    /// showing the same number three times. All counters respect the date
    /// range so the footer agrees with the tabs and Overview;
    /// e.g. "Today" counts requests/turns/sessions whose requests fired
    /// today even if the session itself started yesterday.
    private var totalsLine: String {
        guard let report = model.report, !isBehind else { return "Loading…" }
        let total = report.totalCostUSD
        let scope = dateRange == .allTime ? "all time" : query.rangeLabel.lowercased()
        switch report.query.tab {
        case .overview:
            return "\(formatUSD(total)) · \(report.sessionCount) sessions · \(report.turnCount) turns · \(scope)"
        case .projects:
            return "\(formatUSD(total)) across \(report.sessionCount) sessions · \(scope)"
        case .skills:
            let footer = ReportsSkillMetrics.footerSummary(for: report.skills)
            return "\(formatUSD(footer.totalCostUSD)) total · \(footer.invocationCount) skill invocations · \(scope)"
        case .models:
            return "\(formatUSD(total)) across \(report.requestCount) requests · \(scope)"
        case .composition:
            guard let result = report.composition, result.hasData else {
                return "No composition data · \(scope)"
            }
            // Track the visible lens: Cost leads with dollars + the top driver;
            // Tokens leads with output volume.
            if compositionMode == .cost, result.hasCostData, let top = result.topCost {
                let share = Int((top.share * 100).rounded())
                return "\(formatUSD(result.totalCostUSD)) total · \(share)% \(top.category.label.lowercased()) · \(scope)"
            }
            let thinking = result.thinkingShare.map {
                " · \(Int(($0 * 100).rounded()))% thinking"
            } ?? ""
            return "\(TimelineOverviewView.formatTokens(result.generationTokens)) output tokens\(thinking) · \(scope)"
        case .hours:
            // Hours uses its own rolling window; the footer reports
            // sample count rather than dollar totals.
            guard activeProvider == .claudeCode else {
                return "Claude Code statusline samples only · 14-day rolling window"
            }
            let n = activeSampleStore?.samples.count ?? 0
            return "\(n) statusline samples · 14-day rolling window"
        }
    }

    private var isExportDisabled: Bool {
        guard let report = model.report, !isBehind else { return true }
        switch report.query.tab {
        case .overview: return report.timeline.isEmpty
        case .projects: return report.projects.isEmpty
        case .skills:   return report.skills.isEmpty
        case .models:   return report.models.isEmpty
        case .composition: return report.composition?.hasData != true
        case .hours:    return (activeSampleStore?.samples.isEmpty ?? true)
        }
    }

    // MARK: - CSV export

    private func exportCurrentTabAsCSV() {
        guard let report = model.report else { return }
        let csv: String
        switch report.query.tab {
        case .overview:
            csv = ReportsCSVExporter.timelineCSV(report.timeline, granularity: report.query.granularity)
        case .projects:
            csv = ReportsCSVExporter.projectsCSV(report.projects.sorted(using: projectSort))
        case .skills:
            csv = ReportsCSVExporter.skillsCSV(report.skills.sorted(using: skillSort), provider: activeProvider)
        case .models:
            csv = ReportsCSVExporter.modelsCSV(report.models.sorted(using: modelSort))
        case .composition:
            csv = compositionCSV(report.composition)
        case .hours:
            // CSV export for Hours not implemented; button disabled.
            csv = ""
        }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = ReportsCSVExporter.suggestedFilename(
            tab: selectedTab.title,
            provider: activeProvider)
        panel.allowedContentTypes = [UTType.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "Export \(selectedTab.title) CSV"

        // NSSavePanel fires its completion on the main thread
        // (documented AppKit behavior), so `assumeIsolated` lets us
        // call MainActor-isolated APIs like `NSAlert(error:)` without
        // Swift 6 cross-actor warnings.
        let completion: @Sendable (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                do {
                    try csv.data(using: .utf8)?.write(to: url, options: .atomic)
                } catch {
                    let alert = NSAlert(error: error)
                    alert.runModal()
                }
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(panel.runModal())
        }
    }

    /// Composition tab CSV — includes BOTH lenses (cost + tokens) so the export
    /// always contains whatever the user is looking at, regardless of the
    /// current toggle. `value` is USD for the cost rows, est tokens otherwise.
    private func compositionCSV(_ result: ContextComposition.Result?) -> String {
        guard let result, result.hasData else { return "" }
        var lines = ["lens,group,category,value,unit,kind,share_percent"]
        func share(_ v: Double, _ total: Double) -> Int {
            total > 0 ? Int((v / total * 100).rounded()) : 0
        }
        // Cost lens — the unified $ bar.
        for slice in result.cost {
            lines.append("cost,Total,\(slice.category.label),\(String(format: "%.4f", slice.costUSD)),USD,estimate,\(share(slice.costUSD, result.totalCostUSD))")
        }
        // Tokens lens — the two bars.
        func emitTokens(_ group: String, _ slices: [ContextComposition.Slice], total: Int) {
            for slice in slices.sorted(by: { $0.estTokens > $1.estTokens }) {
                lines.append("tokens,\(group),\(slice.category.label),\(slice.estTokens),tokens,\(slice.isEstimate ? "estimate" : "actual"),\(share(Double(slice.estTokens), Double(total)))")
            }
        }
        emitTokens("Generation", result.generation, total: result.generationTokens)
        emitTokens("Context", result.context, total: result.contextTokens)
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    @ViewBuilder
    private func emptyState(title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 28))
                .foregroundStyle(.secondary.opacity(0.6))
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .multilineTextAlignment(.center)
        .padding()
    }

    /// Scales precision to magnitude: sub-dollar amounts keep extra
    /// decimals so `$0.007` doesn't round to `$0.01` (material for
    /// skill-call averages); dollar-plus amounts round to cents.
    private func formatUSD(_ value: Double) -> String {
        if value == 0 { return "$0.00" }
        if value < 0.01 { return String(format: "$%.4f", value) }
        if value < 1.0 { return String(format: "$%.3f", value) }
        return String(format: "$%.2f", value)
    }

    // MARK: - Enums

    enum Tab: String, CaseIterable, Identifiable {
        case overview, projects, skills, models, composition, hours
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: return "Overview"
            case .projects: return "Projects"
            case .skills: return "Skills"
            case .models: return "Models"
            case .composition: return "Composition"
            case .hours: return "Hours"
            }
        }
    }

    /// Overview bucket size. Maps onto the analyzer granularity; hourly is
    /// not a user choice (it's range-driven), so it's absent here.
    enum OverviewPeriod: String, CaseIterable, Identifiable {
        case day, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .day: return "Day"
            case .week: return "Week"
            case .month: return "Month"
            }
        }
        var granularity: UsageTimelineAnalyzer.Granularity {
            switch self {
            case .day: return .day
            case .week: return .week
            case .month: return .month
            }
        }
    }

    enum DateRangeOption: String, CaseIterable, Identifiable {
        case allTime, today, yesterday, last24h, last7days, last30days, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .allTime: return "All time"
            case .today: return "Today"
            case .yesterday: return "Yesterday"
            case .last24h: return "Last 24h"
            case .last7days: return "Last 7 days"
            case .last30days: return "Last 30 days"
            case .custom: return "Custom…"
            }
        }
        /// `.custom` returns nil — its bounds come from the view's From/To
        /// pickers (`ReportsQuery.bounds`), not a preset rule.
        var filterCase: SessionFilter.DateRange? {
            switch self {
            case .allTime: return nil
            case .today: return .today
            case .yesterday: return .yesterday
            case .last24h: return .last24h
            case .last7days: return .last7Days
            case .last30days: return .last30days
            case .custom: return nil
            }
        }

        /// Sub-day ranges (Today / Last 24h) use hourly so the user
        /// sees an intraday distribution — collapsing 24 hours into
        /// 1–2 daily bars defeats the point of a short window.
        var granularity: UsageTimelineAnalyzer.Granularity {
            switch self {
            case .today, .yesterday, .last24h: return .hour
            default: return .day
            }
        }

        /// Zero-fill range for the Overview chart. Returns nil for
        /// `allTime` so the analyzer infers min/max from observed data.
        var zeroFillRange: UsageTimelineAnalyzer.DayRange? {
            let cal = Calendar.autoupdatingCurrent
            let now = Date()
            switch self {
            case .allTime:
                return nil
            case .today:
                // Today 00:00 → current hour-start. Analyzer floors
                // `to` to the enclosing hour anyway; explicit hour
                // start keeps the intent legible.
                let start = cal.startOfDay(for: now)
                let currentHour = cal.dateInterval(of: .hour, for: now)?.start ?? now
                return .init(from: start, to: currentHour)
            case .yesterday:
                // 24 hourly buckets: [yesterday 00:00, yesterday 23:00]
                // inclusive on both ends. Unlike today (running up to
                // the current hour), yesterday is a completed 24-hour
                // window.
                let todayStart = cal.startOfDay(for: now)
                let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart)
                    ?? todayStart.addingTimeInterval(-86_400)
                let yesterdayLastHour = cal.date(byAdding: .hour, value: 23, to: yesterdayStart)
                    ?? todayStart.addingTimeInterval(-3600)
                return .init(from: yesterdayStart, to: yesterdayLastHour)
            case .last24h:
                // Rolling 24 hourly buckets: [currentHour - 23h,
                // currentHour] inclusive. Matches
                // `SessionFilter.DateRange.last24h.resolveBounds()`'s
                // (now - 24h, now) semantic, snapped to hour boundaries.
                let currentHour = cal.dateInterval(of: .hour, for: now)?.start ?? now
                let start = cal.date(byAdding: .hour, value: -23, to: currentHour)
                    ?? currentHour.addingTimeInterval(-23 * 3600)
                return .init(from: start, to: currentHour)
            case .last7days:
                // 7 daily buckets: [startOfDay(now - 6d), startOfDay(now)]
                // inclusive — a rolling week ending today.
                let start = cal.startOfDay(
                    for: now.addingTimeInterval(-6 * 24 * 3600))
                let end = cal.startOfDay(for: now)
                return .init(from: start, to: end)
            case .last30days:
                let start = cal.startOfDay(
                    for: now.addingTimeInterval(-30 * 24 * 3600))
                let end = cal.startOfDay(for: now)
                return .init(from: start, to: end)
            case .custom:
                // Bounds depend on the user's From/To pickers, which the
                // enum can't see — `ReportsQuery.zeroFillRange`
                // supplies them.
                return nil
            }
        }
    }
}

/// Coverage note (4.4): totals are honest-but-partial while the
/// background index is still importing sources. Its own view because the
/// progress changes many times a second.
private struct ReportsCoverageNote: View {
    let store: AppStateStore

    var body: some View {
        let progress = store.launchProgress
        if store.sqliteConversationSource != nil, progress.phase == .indexing, progress.pendingUnits > 0 {
            let done = min(progress.processedUnits, progress.pendingUnits)
            Label(
                "Indexing \(done)/\(progress.pendingUnits) sessions — totals update as imports land",
                systemImage: "clock.arrow.2.circlepath"
            )
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
    }
}

enum ReportsSkillMetrics {
    static func rows(
        turnsBySession: [String: [Turn]],
        provider: ProviderKind,
        knownCodexSkillNames: Set<String>? = nil,
        turnTimestampRange: ClosedRange<Date>? = nil
    ) -> [CostAnalyzer.SkillSummary] {
        CostAnalyzer.bySkill(
            turnsBySession,
            provider: provider,
            knownCodexSkillNames: provider == .codex ? knownCodexSkillNames : nil,
            turnTimestampRange: turnTimestampRange
        )
    }

    static func invocationCount(
        turnsBySession: [String: [Turn]],
        provider: ProviderKind,
        knownCodexSkillNames: Set<String>? = nil,
        turnTimestampRange: ClosedRange<Date>? = nil
    ) -> Int {
        var count = 0
        let effectiveKnownCodexSkillNames = provider == .codex ? knownCodexSkillNames : nil
        for (_, turns) in turnsBySession {
            for turn in turns {
                if let range = turnTimestampRange {
                    guard let start = turn.startTime,
                          range.contains(start)
                    else { continue }
                }
                guard let text = turn.promptStep?.text,
                      CostAnalyzer.extractSkillName(
                        from: text,
                        provider: provider,
                        knownCodexSkillNames: effectiveKnownCodexSkillNames
                      ) != nil
                else { continue }
                count += 1
            }
        }
        return count
    }

    static func footerSummary(
        for rows: [CostAnalyzer.SkillSummary]
    ) -> (totalCostUSD: Double, invocationCount: Int) {
        rows.reduce(into: (totalCostUSD: 0, invocationCount: 0)) { partial, row in
            partial.totalCostUSD += row.totalCost.totalCostUSD
            partial.invocationCount += row.invocationCount
        }
    }

    static func commandPrefix(for provider: ProviderKind) -> String {
        CostAnalyzer.skillCommandPrefix(for: provider)
    }
}
