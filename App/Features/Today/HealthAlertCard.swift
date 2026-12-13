import OpenMicCore
import SwiftUI

/// Today: "OpenMic was closed for using too much memory" (or froze, or crashed), shown once per
/// new problem that iOS reports through MetricKit, with Share Report and Dismiss
/// (Javier 2026-12-13, option A). Those reports stay on the iPhone, so this card is how they
/// reach the developer while testing.
struct HealthAlertCard: View {
    let collector: MetricKitCollector
    let alert: HealthAlert

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(alert.title).font(.callout.weight(.semibold))
                Text(alert.message).font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    ShareLink(items: collector.exportFiles()) {
                        Label("Share Report", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    Button("Dismiss") { withAnimation { collector.markSeen() } }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .glassEffect(.regular.tint(.orange.opacity(0.15)), in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }
}
