import SwiftUI

/// Picks a number of minutes: quick choices, or any number via "Custom…".
struct MinutesPicker: View {
    var title: LocalizedStringKey
    @Binding var minutes: Int
    var presets: [Int] = [0, 5, 10, 15, 30, 60]
    /// What 0 means here, e.g. "On time" or "Don’t repeat".
    var zeroLabel: LocalizedStringKey = "On time"
    /// Suffix that says which way the minutes count, e.g. "before".
    var suffix = ""

    private static let customTag = -1
    @ViewState private var isCustom = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                if isCustom || !presets.contains(minutes) {
                    TextField(title, value: Binding(
                        get: { minutes },
                        set: { minutes = min(max($0, presets.contains(0) ? 0 : 1), 24 * 60) }
                    ), format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 54)
                    Text("min").foregroundStyle(.secondary)
                }
                Picker(title, selection: Binding(
                    get: { isCustom || !presets.contains(minutes) ? Self.customTag : minutes },
                    set: { choice in
                        isCustom = choice == Self.customTag
                        if !isCustom { minutes = choice }
                    }
                )) {
                    ForEach(presets, id: \.self) { preset in
                        if preset == 0 { Text(zeroLabel).tag(0) } else { Text(label(preset)).tag(preset) }
                    }
                    Divider()
                    Text("Custom…").tag(Self.customTag)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func label(_ minutes: Int) -> String {
        suffix.isEmpty ? formatMinutes(minutes) : "\(formatMinutes(minutes)) \(suffix)"
    }
}
