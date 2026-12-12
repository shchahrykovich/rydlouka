import SwiftUI

/// Which agent a limit belongs to, drawn as its mark: Claude's spark or the OpenAI knot for Codex.
enum AgentLogo: Equatable {
    case claude, codex

    func view(size: CGFloat = 13) -> some View {
        Canvas { context, canvas in
            let k = canvas.width / 16
            let center = CGPoint(x: 8 * k, y: 8 * k)
            switch self {
            case .claude:
                // rounded rays of uneven length meeting at the centre
                for (index, length) in [7.4, 5.6, 7.0, 6.0, 7.6, 5.4, 6.8, 6.2, 7.5, 5.7, 7.1, 6.1].enumerated() {
                    let angle = Double(index * 30 + 12) * .pi / 180
                    var ray = Path()
                    ray.move(to: CGPoint(x: center.x + cos(angle) * 0.8 * k, y: center.y + sin(angle) * 0.8 * k))
                    ray.addLine(to: CGPoint(x: center.x + cos(angle) * length * k, y: center.y + sin(angle) * length * k))
                    context.stroke(ray, with: .color(Self.clay), style: StrokeStyle(lineWidth: 1.75 * k, lineCap: .round))
                }
            case .codex:
                // six rounded links turned 60° apart
                let link = Path(roundedRect: CGRect(x: -2.4 * k, y: -6.6 * k, width: 4.8 * k, height: 8.4 * k), cornerRadius: 2.4 * k)
                for index in 0 ..< 6 {
                    let turn = CGAffineTransform(rotationAngle: Double(index) * .pi / 3).concatenating(.init(translationX: center.x, y: center.y))
                    context.stroke(link.applying(turn), with: .foreground, lineWidth: 1.15 * k)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static let clay = Color(red: 0.85, green: 0.47, blue: 0.34)
}
