import OpenMicCore
import SwiftUI

/// Today's banner for conversations waiting for a summary (mockups A–D, Javier 2026-12-16):
/// says why, shows progress after Summarize Now, and a "ready" note that hides itself.
/// Same shape as `ErrorBanner`; the "ready" note is tinted green.
struct SummaryBannerView: View {
    let banner: SummaryBanner
    var onAction: () -> Void
    var onDismiss: () -> Void
    /// Called when the "ready" note has been up for `SummaryBanner.doneNoteSeconds`.
    var onDoneNoteExpired: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(banner.title)
                    .font(.callout.weight(.semibold))
                Text(banner.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if case .summarizing(let run) = banner {
                    ProgressView(value: run.fraction)
                        .tint(.accentColor)
                        .padding(.top, 6)
                        .animation(.easeInOut, value: run.fraction)
                } else if let action = banner.actionTitle {
                    Button(action, action: onAction)
                        .font(.footnote.weight(.semibold))
                        .padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            Button(isRunning ? "Hide" : "Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding()
        .glassEffect(.regular.tint(tint.opacity(0.15)), in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .task(id: isDone) {
            guard isDone else { return }
            try? await Task.sleep(for: .seconds(SummaryBanner.doneNoteSeconds))
            guard !Task.isCancelled else { return }
            onDoneNoteExpired()
        }
    }

    private var isRunning: Bool { if case .summarizing = banner { true } else { false } }
    private var isDone: Bool { if case .done = banner { true } else { false } }
    private var tint: Color { isDone ? .green : .orange }

    @ViewBuilder private var icon: some View {
        switch banner {
        case .waiting(_, _, let retried):
            Image(systemName: retried ? "exclamationmark.triangle.fill" : "clock")
                .foregroundStyle(.orange)
        case .summarizing(let run):
            ZStack {
                Circle().stroke(.secondary.opacity(0.3), lineWidth: 3)
                Circle().trim(from: 0, to: max(run.fraction, 0.05))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut, value: run.fraction)
            }
            .padding(2)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        }
    }
}
