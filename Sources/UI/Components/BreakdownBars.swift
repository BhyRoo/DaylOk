import SwiftUI
import Domain

/// Ranked horizontal bars with the label *above* each bar.
///
/// Replaces a pie or an axis-labelled bar chart for category/priority splits:
/// at this size a donut cannot carry its own legend, and labels drawn inside
/// bars collide as soon as a name is long.
struct BreakdownBars: View {
    var slices: [BreakdownSlice]
    var limit: Int = 8
    /// What the number after each label means.
    var unit: Unit = .tasks

    enum Unit {
        case tasks
        case minutes
    }

    var body: some View {
        let shown = Array(slices.prefix(limit))
        let maximum = max(1, shown.map(value).max() ?? 1)

        if shown.isEmpty {
            Text("No data in this range.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(shown) { slice in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(slice.label)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(caption(slice))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.subtleBackground)
                                Capsule()
                                    .fill(Color(hex: slice.colorHex))
                                    .frame(
                                        width: max(
                                            3,
                                            geometry.size.width * CGFloat(value(slice)) / CGFloat(maximum)
                                        )
                                    )
                            }
                        }
                        .frame(height: 6)
                        .accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine)
                }
                if slices.count > limit {
                    Text("+\(slices.count - limit) more")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func value(_ slice: BreakdownSlice) -> Int {
        switch unit {
        case .tasks: slice.count
        case .minutes: slice.minutes
        }
    }

    private func caption(_ slice: BreakdownSlice) -> String {
        switch unit {
        case .tasks:
            slice.minutes > 0 ? "\(slice.count) · \(formatMinutes(slice.minutes))" : "\(slice.count)"
        case .minutes:
            formatMinutes(slice.minutes)
        }
    }
}
