import SwiftUI

/// Kynora's "K", drawn as vectors: the same shape and colours as
/// `Resources/icon.svg`, without the tile. Change both together.
struct KynoraMark: View {
    /// The part of the icon's 1000-unit grid that the K fills.
    private static let bounds = CGRect(x: 55, y: 65, width: 893, height: 765)

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.bounds.width, size.height / Self.bounds.height)
            context.translateBy(
                x: (size.width - Self.bounds.width * scale) / 2, y: (size.height - Self.bounds.height * scale) / 2
            )
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -Self.bounds.minX, y: -Self.bounds.minY)
            context.fill(Self.leg, with: .linearGradient(
                Gradient(colors: [Color(hex: "#3D86F0"), Color(hex: "#4FBDE8")]),
                startPoint: CGPoint(x: 440, y: 440), endPoint: CGPoint(x: 948, y: 830)
            ))
            context.fill(Self.stem, with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(hex: "#5B74F7"), location: 0), .init(color: Color(hex: "#7468F5"), location: 0.55),
                    .init(color: Color(hex: "#8B78FA"), location: 1),
                ]),
                startPoint: CGPoint(x: 55, y: 130), endPoint: CGPoint(x: 55, y: 812)
            ))
            context.fill(Self.arm, with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(hex: "#8A6CF8"), location: 0), .init(color: Color(hex: "#7C6CF7"), location: 0.6),
                    .init(color: Color(hex: "#7A70F8"), location: 1),
                ]),
                startPoint: CGPoint(x: 948, y: 65), endPoint: CGPoint(x: 150, y: 720)
            ))
        }
        .aspectRatio(Self.bounds.width / Self.bounds.height, contentMode: .fit)
        .accessibilityLabel("Kynora")
    }

    private static let leg = Path { path in
        path.move(to: CGPoint(x: 625, y: 440))
        path.addLine(to: CGPoint(x: 932, y: 762))
        path.addQuadCurve(to: CGPoint(x: 932, y: 826), control: CGPoint(x: 965, y: 802))
        path.addQuadCurve(to: CGPoint(x: 910, y: 830), control: CGPoint(x: 924, y: 830))
        path.addLine(to: CGPoint(x: 700, y: 830))
        path.addQuadCurve(to: CGPoint(x: 592, y: 783), control: CGPoint(x: 637, y: 830))
        path.addLine(to: CGPoint(x: 440, y: 625))
        path.closeSubpath()
    }

    private static let stem = Path { path in
        path.move(to: CGPoint(x: 55, y: 290))
        path.addQuadCurve(to: CGPoint(x: 215, y: 130), control: CGPoint(x: 55, y: 130))
        path.addLine(to: CGPoint(x: 398, y: 130))
        path.addQuadCurve(to: CGPoint(x: 446, y: 164), control: CGPoint(x: 428, y: 130))
        path.addQuadCurve(to: CGPoint(x: 438, y: 200), control: CGPoint(x: 454, y: 184))
        path.addLine(to: CGPoint(x: 245, y: 395))
        path.addLine(to: CGPoint(x: 245, y: 475))
        path.addLine(to: CGPoint(x: 440, y: 625))
        path.addLine(to: CGPoint(x: 260, y: 795))
        path.addQuadCurve(to: CGPoint(x: 215, y: 812), control: CGPoint(x: 242, y: 812))
        path.addQuadCurve(to: CGPoint(x: 55, y: 660), control: CGPoint(x: 55, y: 812))
        path.closeSubpath()
    }

    private static let arm = Path { path in
        path.move(to: CGPoint(x: 245, y: 475))
        path.addLine(to: CGPoint(x: 608, y: 115))
        path.addQuadCurve(to: CGPoint(x: 712, y: 65), control: CGPoint(x: 658, y: 65))
        path.addLine(to: CGPoint(x: 908, y: 65))
        path.addQuadCurve(to: CGPoint(x: 945, y: 92), control: CGPoint(x: 938, y: 65))
        path.addQuadCurve(to: CGPoint(x: 930, y: 134), control: CGPoint(x: 948, y: 112))
        path.addLine(to: CGPoint(x: 440, y: 625))
        path.addLine(to: CGPoint(x: 340, y: 720))
        path.addLine(to: CGPoint(x: 150, y: 570))
        path.closeSubpath()
    }
}
