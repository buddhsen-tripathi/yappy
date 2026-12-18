import SwiftUI

/// Where the speech model stands, and the one thing to do about it: download it, watch it download,
/// retry, or wait while it's prepared for this Mac. Used in onboarding and Settings › Model.
struct ModelSetup: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            switch (state.model, state.download) {
            case (_, .running(let done, let total)?):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .progressViewStyle(.linear)
                    .frame(width: 260)
                Text("\(Self.mb(done)) of \(Self.mb(total))")
                    .font(Theme.Typography.caption.monospacedDigit())
                    .foregroundStyle(Theme.Palette.inkSecondary)
            case (_, .failed(let why)?):
                Text(why).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.live)
                    .multilineTextAlignment(.center)
                PillButton("Try again", kind: .primary) { state.requestModelDownload() }
            case (.missing, nil):
                PillButton("Download the speech model · \(Self.mb(ModelRelease.current.bytes))", kind: .primary) {
                    state.requestModelDownload()
                }
                Text("Once, from heyyappy.com. After that, Yappy never connects to anything.")
                    .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
            case (.loading, nil):
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView().controlSize(.small)
                    Text("Preparing it for this Mac. The first time takes about 10 seconds.")
                }
                .font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
            case (.ready, nil):
                Label("Speech model ready", systemImage: "checkmark.circle.fill")
                    .font(Theme.Typography.body.weight(.medium))
                    .foregroundStyle(Theme.Palette.success)
            case (.failed(let why), nil):
                Text(why).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.live)
                    .multilineTextAlignment(.center)
            }
        }
        .animation(Theme.Motion.fade, value: state.download)
    }

    static func mb(_ bytes: Int64) -> String { "\((bytes + 500_000) / 1_000_000) MB" }
}
