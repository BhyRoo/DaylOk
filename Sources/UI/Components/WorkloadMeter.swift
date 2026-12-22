import SwiftUI
import Domain

/// Horizontal capacity bar: planned time against the day's capacity, with the
/// overload portion called out in its own colour.
struct WorkloadMeter: View {
    var workload: Workload
    var showsLabels: Bool = true

    private var fraction: Double { min(1, workload.utilisation) }
    private var overloadFraction: Double {
        workload.capacityMinutes > 0
            ? min(1, Double(workload.overloadMinutes) / Double(workload.capacityMinutes))
            : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLabels {
                HStack {
                    Text("\(formatMinutes(workload.plannedMinutes)) planned")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text(
                        workload.isOverloaded
                            ? "\(formatMinutes(workload.overloadMinutes)) over capacity"
                            : "\(formatMinutes(workload.remainingMinutes)) free"
                    )
                    .font(.caption)
                    .foregroundStyle(workload.isOverloaded ? Theme.danger : .secondary)
                }
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.subtleBackground)
                    Capsule()
                        .fill(workload.isOverloaded ? Theme.warning : Color.accentColor)
                        .frame(width: geometry.size.width * fraction)
                    if workload.isOverloaded {
                        Capsule()
                            .fill(Theme.danger)
                            .frame(width: geometry.size.width * overloadFraction)
                            .offset(x: geometry.size.width * (1 - overloadFraction))
                    }
                }
            }
            .frame(height: 8)
            .accessibilityElement()
            .accessibilityLabel("Planned workload")
            .accessibilityValue(formatPercent(workload.utilisation) + " of capacity")

            if showsLabels {
                HStack(spacing: 10) {
                    legend("Capacity", formatMinutes(workload.capacityMinutes))
                    legend("Logged", formatMinutes(workload.actualMinutes))
                    legend("Tasks", "\(workload.completedCount)/\(workload.taskCount)")
                }
            }
        }
    }

    private func legend(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
        .font(.caption2)
    }
}

/// Planning warnings, shown where the user is about to commit to a day.
struct WarningList: View {
    var warnings: [PlanWarning]

    var body: some View {
        if warnings.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.success)
                    .accessibilityHidden(true)
                Text("No scheduling conflicts.").font(.callout).foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(warnings) { warning in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: warning.severity.symbolName)
                            .foregroundStyle(warning.severity.color)
                            .font(.system(size: 12))
                            .accessibilityHidden(true)
                        Text(warning.message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
