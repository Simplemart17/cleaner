import SwiftUI

/// Turns today's free-space number into a direction: are you filling up, how
/// fast, and roughly when do you run out.
struct StorageTrendCard: View {
    var trend = StorageTrend.shared

    var body: some View {
        if let summary = trend.summary {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Eyebrow(text: "Trend")
                        Spacer()
                        if let days = trend.daysUntilFull, days < 60 {
                            Text("\(days) days left")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(
                                    (days < 21 ? Color.red : Color.orange).opacity(0.15),
                                    in: Capsule()
                                )
                                .foregroundStyle(days < 21 ? .red : .orange)
                        }
                    }
                    HStack(alignment: .center, spacing: 14) {
                        Sparkline(points: trend.sparkline())
                            .frame(width: 110, height: 34)
                        Text(summary)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    Text("Based on \(trend.samples.count) measurements over the last 30 days.")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// Minimal line chart of normalized values, oldest to newest.
struct Sparkline: View {
    let points: [Double]

    var body: some View {
        GeometryReader { proxy in
            if points.count >= 2 {
                let step = proxy.size.width / CGFloat(points.count - 1)
                Path { path in
                    for (index, value) in points.enumerated() {
                        let x = CGFloat(index) * step
                        // Higher free space draws higher on screen.
                        let y = proxy.size.height * (1 - CGFloat(value))
                        if index == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                }
                .stroke(
                    (points.last ?? 0) < (points.first ?? 0) ? Color.orange : Theme.accent,
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                )
            } else {
                Text("Not enough data yet")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}
