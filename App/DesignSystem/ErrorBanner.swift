import OpenMicCore
import SwiftUI

/// Inline, dismissible problem banner with the error's recovery action
/// (HIG: explain what happened and what to do, in plain language).
struct ErrorBanner: View {
    let error: OpenMicError
    var onRetry: (() -> Void)?
    var onDismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(error.errorDescription ?? "Something went wrong.")
                    .font(.callout.weight(.semibold))
                if let suggestion = error.recoverySuggestion {
                    Text(suggestion).font(.footnote).foregroundStyle(.secondary)
                }
                action
            }
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding()
        .glassEffect(.regular.tint(.orange.opacity(0.15)), in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var action: some View {
        switch error.recovery {
        case .openSettings:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .font(.footnote.weight(.semibold))
            .padding(.top, 4)
        case .retry where onRetry != nil:
            Button("Try Again") { onRetry?() }
                .font(.footnote.weight(.semibold))
                .padding(.top, 4)
        default:
            EmptyView()
        }
    }
}
