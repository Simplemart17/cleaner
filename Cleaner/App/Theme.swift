import SwiftUI

enum Theme {
    /// Fresh mint — the app's single accent, used for progress and success.
    static let accent = Color(red: 0.16, green: 0.72, blue: 0.60)
    static let accentSoft = Color(red: 0.16, green: 0.72, blue: 0.60).opacity(0.14)

    static let ringGradient = AngularGradient(
        colors: [accent, Color(red: 0.25, green: 0.62, blue: 0.85), accent],
        center: .center
    )

    static func pressureColor(for label: String) -> Color {
        switch label {
        case "Critical": return .red
        case "Elevated": return .orange
        default: return accent
        }
    }
}

/// Session-wide running total of space freed. Every cleaner reports into it;
/// the dashboard and toolbar ticker animate as it grows.
@MainActor
@Observable
final class CleanupLedger {
    static let shared = CleanupLedger()
    private(set) var totalFreed: Int64 = 0

    func record(freed: Int64) {
        guard freed > 0 else { return }
        withAnimation(.snappy) {
            totalFreed += freed
        }
    }
}

// MARK: - Shared components

struct MetricText: View {
    let value: String
    var size: CGFloat = 34

    var body: some View {
        Text(value)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .contentTransition(.numericText())
    }
}

struct Eyebrow: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .kerning(0.8)
            .foregroundStyle(.secondary)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// The dashboard's storage ring: available space breathing inside used space.
struct RingGauge: View {
    /// 0…1 fraction of the ring to fill.
    let fraction: Double
    var lineWidth: CGFloat = 14

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, fraction)))
                .stroke(
                    Theme.ringGradient,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.8), value: fraction)
        }
    }
}

/// Horizontal stacked bar for the macOS memory breakdown.
struct SegmentBar: View {
    struct Segment: Identifiable {
        let label: String
        let value: Double
        let color: Color
        var id: String { label }
    }

    let segments: [Segment]
    let total: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(segments) { segment in
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: max(0, proxy.size.width * fraction(of: segment)))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 14)
            .clipShape(Capsule())
            .background(Capsule().fill(.quaternary))

            HStack(spacing: 14) {
                ForEach(segments) { segment in
                    Label {
                        Text(segment.label).font(.caption)
                    } icon: {
                        Circle().fill(segment.color).frame(width: 8, height: 8)
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func fraction(of segment: Segment) -> Double {
        total > 0 ? segment.value / total : 0
    }
}

struct EmptyState<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder let actions: Actions

    init(icon: String, title: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(message)
        } actions: {
            actions
                .padding(.top, 8)
        }
    }
}

extension EmptyState where Actions == EmptyView {
    init(icon: String, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}

/// Big call-to-action used to start scans.
struct ScanButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.headline)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .fixedSize()
    }
}

/// Bottom action bar shown while items are selected for deletion.
struct DeleteBar: View {
    let count: Int
    let bytes: Int64
    let noun: String
    var verb: String = "Delete"
    let action: () -> Void

    var body: some View {
        HStack {
            Text("\(count) \(noun) selected")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive, action: action) {
                Text(bytes > 0 ? "\(verb) — free \(Format.bytes(bytes))" : verb)
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        }
        .padding(12)
        .background(.bar, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
    }
}

/// Toolbar ticker showing the session's reclaimed total.
struct ReclaimedTicker: View {
    var ledger = CleanupLedger.shared

    var body: some View {
        if ledger.totalFreed > 0 {
            Label {
                Text(Format.bytes(ledger.totalFreed))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            } icon: {
                Image(systemName: "arrow.down.heart.fill")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.accentSoft, in: Capsule())
            .help("Space reclaimed this session")
        }
    }
}
