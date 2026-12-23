import SwiftUI
import Charts
import Domain
import Services

/// When work happens, what runs over, and why things slip.
struct InsightsCard: View {
    var insights: WorkInsights

    var body: some View {
        Card("Insights", subtitle: "Patterns in your own records", systemImage: "lightbulb") {
            if insights.isEmpty {
                Text("Track some work with Start and Complete; patterns appear here.").foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 24) {
                    hours.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 16) {
                        overruns
                        reasons
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var hours: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("When you work").font(.callout.weight(.semibold))
            Text(insights.bestHour.map { "Most work happens between \(hour($0)) and \(hour($0 + 2))." }
                ?? "At least 5 hours of logged work are needed to name your best hours.")
                .font(.caption).foregroundStyle(.secondary)
            Chart(Array(insights.minutesByHour.enumerated()), id: \.offset) { entry in
                BarMark(x: .value("Hour", entry.offset), y: .value("Minutes", entry.element), width: .fixed(9))
                    .foregroundStyle(isBest(entry.offset) ? Theme.accent : Theme.accent.opacity(0.35))
                    .cornerRadius(2)
                    .accessibilityLabel(hour(entry.offset))
                    .accessibilityValue(formatMinutes(entry.element))
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis { AxisMarks(values: [0, 6, 12, 18]) { value in AxisValueLabel { Text(hour(value.as(Int.self) ?? 0)) } } }
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) }
            .frame(height: 120)
        }
    }

    private var overruns: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Takes longer than estimated").font(.callout.weight(.semibold))
            if insights.overruns.isEmpty {
                Text("No category runs over by 15 % or more.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(insights.overruns) { overrun in
                HStack {
                    Text(overrun.name)
                    Spacer()
                    Text("+\(formatPercent(overrun.ratio - 1)) over \(formatTaskCount(overrun.taskCount))").foregroundStyle(Theme.warning)
                }
                .font(.caption)
            }
        }
    }

    private var reasons: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Why work is delayed").font(.callout.weight(.semibold))
            if insights.delayReasons.isEmpty {
                Text("No delay reasons recorded in this period.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(insights.delayReasons) { reason in
                HStack {
                    Text(reason.reason).lineLimit(2)
                    Spacer()
                    Text("\(reason.count)×").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private func isBest(_ index: Int) -> Bool { insights.bestHour.map { index == $0 || index == $0 + 1 } ?? false }

    private func hour(_ hour: Int) -> String { String(format: "%02d:00", hour % 24) }
}
