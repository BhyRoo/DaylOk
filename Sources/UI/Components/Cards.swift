import SwiftUI

/// A titled container. Every screen is built from these so spacing, corner
/// radius and header weight stay identical across the app.
///
/// Generic over its header accessory (a button, a progress spinner…) rather
/// than taking `AnyView`, so SwiftUI keeps the accessory's real type.
///
/// Titles given as literals are `LocalizedStringKey`s and get localized;
/// titles passed as `String` values (user data, computed labels) are shown
/// verbatim.
struct Card<Content: View, Accessory: View>: View {
    private var title: Text?
    private var subtitle: Text?
    private var systemImage: String?
    private var accessory: Accessory?
    private var content: Content

    private init(
        title: Text?,
        subtitle: Text?,
        systemImage: String?,
        accessory: Accessory?,
        content: Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.accessory = accessory
        self.content = content
    }

    /// A card with a header accessory: `Card("Title") { body } accessory: { button }`.
    init(
        _ title: LocalizedStringKey? = nil,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(
            title: title.map { Text($0) },
            subtitle: subtitle.map { Text($0) },
            systemImage: systemImage,
            accessory: accessory(),
            content: content()
        )
    }

    /// Verbatim-text variant of the accessory initializer.
    @_disfavoredOverload
    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        systemImage: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.init(
            title: title.map { Text(verbatim: $0) },
            subtitle: subtitle.map { Text(verbatim: $0) },
            systemImage: systemImage,
            accessory: accessory(),
            content: content()
        )
    }

    /// Source-compatible form taking an already-built, optional accessory
    /// (previously `AnyView?`). Prefer the trailing `accessory:` closure.
    init(
        _ title: LocalizedStringKey? = nil,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        accessory: Accessory?,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title.map { Text($0) },
            subtitle: subtitle.map { Text($0) },
            systemImage: systemImage,
            accessory: accessory,
            content: content()
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || accessory != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .foregroundStyle(.secondary)
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let title {
                            title.font(.headline)
                                .accessibilityAddTraits(.isHeader)
                        }
                        if let subtitle {
                            subtitle.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if let accessory {
                        accessory
                    }
                }
            }
            content
        }
        .padding(Theme.Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Metrics.cardCorner))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.cardCorner)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

extension Card where Accessory == EmptyView {
    /// A card without a header accessory.
    init(
        _ title: LocalizedStringKey? = nil,
        subtitle: LocalizedStringKey? = nil,
        systemImage: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title.map { Text($0) },
            subtitle: subtitle.map { Text($0) },
            systemImage: systemImage,
            accessory: nil,
            content: content()
        )
    }

    /// Verbatim-text variant.
    @_disfavoredOverload
    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        systemImage: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title.map { Text(verbatim: $0) },
            subtitle: subtitle.map { Text(verbatim: $0) },
            systemImage: systemImage,
            accessory: nil,
            content: content()
        )
    }
}

/// Single headline number with a caption.
struct MetricTile: View {
    var title: String
    var value: String
    var caption: String?
    var tint: Color = .accentColor
    var systemImage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                }
                Text(title).font(.caption.weight(.medium))
            }
            .foregroundStyle(tint)

            Text(value)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            if let caption {
                Text(caption).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Metrics.cardCorner))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.cardCorner).stroke(Theme.hairline, lineWidth: 1)
        )
    }
}

struct EmptyStateView: View {
    var systemImage: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

/// Section label used inside cards and lists.
struct SectionLabel: View {
    var text: String
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            Text(text.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(0.6)
            if let count {
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Theme.subtleBackground, in: Capsule())
                    .foregroundStyle(.secondary)
            }
        }
    }
}
