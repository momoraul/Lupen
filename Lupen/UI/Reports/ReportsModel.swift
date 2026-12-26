//
//  ReportsModel.swift
//  Lupen
//
//  Created by jaden on 2026/12/26.
//

import Foundation

/// What is picked in the Reports window. Holds no `Date()` that moves on its
/// own, so it stays equal until somebody picks something else.
struct ReportsQuery: Equatable, Sendable {
    /// The index to read. Two sources can be of the same provider.
    var index: ObjectIdentifier?
    var provider: ProviderKind
    var tab: ReportsView.Tab
    var dateRange: ReportsView.DateRangeOption
    var customFrom: Date
    var customTo: Date
    var period: ReportsView.OverviewPeriod
    /// Counts the midnights that passed: "Today" is another day then.
    var day = 0

    /// Per-request timestamp bounds for the current date range. `nil`
    /// means no filter (All time). All Reports aggregators share this so the
    /// Overview chart, tabs, and footer totals agree on a given range.
    /// Bounds evaluate against `request.timestamp` (not
    /// `session.startTime`) so a session that spans midnight contributes
    /// to whichever day(s) its requests actually fired.
    var bounds: ClosedRange<Date>? {
        let range: SessionFilter.DateRange? = dateRange == .custom
            ? SessionFilter.DateRange.customSpanning(customFrom, customTo)
            : dateRange.filterCase
        guard let range else { return nil }
        let (start, end) = range.resolveBounds()
        guard start <= end else { return nil }
        return start...end
    }

    /// True when the active range is sub-day (Today / Yesterday / Last 24h):
    /// the chart is forced to hourly bars and the Day/Week/Month picker is
    /// disabled — bucketing 24 hours into 1–2 daily bars defeats the point.
    var isHourly: Bool {
        dateRange != .custom && dateRange.granularity == .hour
    }

    /// Overview-chart granularity. Sub-day ranges force hourly; everything
    /// else follows the user's Day/Week/Month pick.
    var granularity: UsageTimelineAnalyzer.Granularity {
        isHourly ? .hour : period.granularity
    }

    /// Zero-fill window for the Overview chart. Custom fills day-by-day
    /// across the picked span; presets defer to the enum.
    var zeroFillRange: UsageTimelineAnalyzer.DayRange? {
        guard dateRange == .custom, let bounds else {
            return dateRange == .custom ? nil : dateRange.zeroFillRange
        }
        let cal = Calendar.autoupdatingCurrent
        return .init(
            from: cal.startOfDay(for: bounds.lowerBound),
            to: cal.startOfDay(for: bounds.upperBound)
        )
    }

    /// Human label for the active range — the picked span for custom.
    var rangeLabel: String {
        guard dateRange == .custom, let bounds else { return dateRange.title }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return "\(formatter.string(from: bounds.lowerBound)) – \(formatter.string(from: bounds.upperBound))"
    }
}

/// What the index says about one query. Only what its tab shows is filled in.
struct Report: Sendable {
    let query: ReportsQuery
    var timeline: [UsageTimelineAnalyzer.DailyUsageBucket] = []
    var projects: [CostAnalyzer.ProjectSummary] = []
    var skills: [CostAnalyzer.SkillSummary] = []
    var models: [CostAnalyzer.ModelSummary] = []
    var composition: ContextComposition.Result?
    var topToolOutputs: [ToolOutputCost] = []
    var hourlyCosts: [StoreRequestCostPoint] = []
    var totalCostUSD: Double = 0
    var requestCount = 0
    var sessionCount = 0
    var turnCount = 0

    /// Hours-tab rolling window. Independent of the global date-range
    /// picker (which targets per-day rollups, not per-hour patterns).
    /// 7 days is short enough that the user's recent rhythm dominates
    /// while still gathering enough pairs per hour for stable
    /// percentiles.
    static let hoursWindowDays = 7

    /// Takes from tens of milliseconds to seconds.
    static func read(_ query: ReportsQuery, from store: ProviderStore) -> Report {
        var report = Report(query: query)
        let bounds = query.bounds
        let (from, to) = (bounds?.lowerBound, bounds?.upperBound)
        switch query.tab {
        case .overview:
            report.timeline = SQLiteReportsProjection.timelineBuckets(
                store: store, granularity: query.granularity, range: query.zeroFillRange
            )
            report.readTotals(from: from, to: to, in: store)
        case .projects:
            report.projects = SQLiteReportsProjection.projectSummaries(store: store, from: from, to: to)
            report.readTotals(from: from, to: to, in: store)
        case .models:
            report.models = SQLiteReportsProjection.modelSummaries(store: store, from: from, to: to)
            report.readTotals(from: from, to: to, in: store)
        case .skills:
            report.skills = SQLiteReportsProjection.skillSummaries(store: store, from: from, to: to)
        case .composition:
            if let aggregate = try? store.contextCompositionAggregate(from: from, to: to) {
                report.composition = ContextComposition.make(from: aggregate)
            }
            report.topToolOutputs = (try? store.topToolOutputs(from: from, to: to, limit: 8)) ?? []
        case .hours:
            let start = Calendar.current.date(byAdding: .day, value: -hoursWindowDays, to: Date())
            report.hourlyCosts = (try? store.requestCostPoints(from: start, to: nil)) ?? []
        }
        return report
    }

    private mutating func readTotals(from: Date?, to: Date?, in store: ProviderStore) {
        totalCostUSD = (try? store.totalCostUSD(from: from, to: to)) ?? 0
        guard let counts = try? store.requestActivityCounts(from: from, to: to) else { return }
        requestCount = counts.requestCount
        sessionCount = counts.sessionCount
        turnCount = counts.turnCount
    }
}

/// Reads the reports off the main thread.
@MainActor @Observable
final class ReportsModel {
    /// A closed window keeps its view, and with it what is picked there.
    var isWindowOpen = false
    /// The last one that was read. Stays on screen while the next one is.
    private(set) var report: Report?

    @ObservationIgnored private var picked: ReportsQuery?
    /// A slow one goes on after another was picked, without holding it up.
    @ObservationIgnored private var reading: [ReportsQuery] = []
    /// The index changed while what is picked was being read.
    @ObservationIgnored private var isOutdated = false

    /// Call again whenever the index has changed.
    func load(_ query: ReportsQuery, from store: ProviderStore?) {
        picked = query
        isOutdated = reading.contains(query)
        guard let store else {
            report = Report(query: query)
            return
        }
        if !isOutdated { read(query, from: store) }
    }

    private func read(_ query: ReportsQuery, from store: ProviderStore) {
        reading.append(query)
        Task {
            let report = await Task.detached(priority: .userInitiated) { Report.read(query, from: store) }.value
            reading.removeAll { $0 == query }
            guard picked == query else { return }
            // Shown even if outdated: the index can change faster than it is read.
            self.report = report
            if isOutdated {
                isOutdated = false
                read(query, from: store)
            }
        }
    }
}
