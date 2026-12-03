import SwiftUI

// MARK: - Lock screen

/// Replaces the Library while the vault is starting, locked, unlocking or failed to open.
struct LibraryLockView: View {
    let model: AppModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.Spacing.xl)
            VStack(spacing: Theme.Spacing.l) {
                emblem
                    .padding(.bottom, Theme.Spacing.s)
                VStack(spacing: Theme.Spacing.s) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text(message)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
                    .padding(.top, Theme.Spacing.s)
            }
            Spacer(minLength: Theme.Spacing.xl)
            footer
                .padding(.bottom, Theme.Spacing.xl)
        }
        .padding(.horizontal, Theme.Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop }
        .animation(Theme.Motion.smooth, value: model.phase)
    }

    // MARK: Content

    private var isFailed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    private var title: String {
        switch model.phase {
        case .starting: "Opening your vault…"
        case .unlocking: "Unlocking…"
        case .failed: "The vault couldn't be opened"
        case .locked, .unlocked: "Your vault is locked"
        }
    }

    private var message: String {
        switch model.phase {
        case let .failed(reason):
            "\(reason)\nYour encrypted files are untouched. Try again, or check the vault in Privacy & Security."
        case .starting:
            "Loading the encryption key from this Mac's Keychain."
        case .unlocking:
            "Confirm with Touch ID or your password to decrypt your history and prompts."
        case .locked, .unlocked:
            "Your history and prompts stay encrypted until you unlock. New copies are still saved — sealed."
        }
    }

    private var emblem: some View {
        ZStack {
            Circle()
                .fill(isFailed
                      ? LinearGradient(colors: [Theme.hex(0xF59E0B), Theme.hex(0xEF4444)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                      : Theme.brandTileGradient)
            Circle()
                .fill(LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0)], startPoint: .top, endPoint: .center))
            Circle()
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.05)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating, isActive: model.phase == .unlocking && !reduceMotion)
                .contentTransition(.symbolEffect(.replace))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        }
        .frame(width: 104, height: 104)
        .shadow(color: (isFailed ? Theme.hex(0xEF4444) : Theme.brand).opacity(0.35), radius: 24, y: 10)
        .accessibilityHidden(true)
    }

    private var symbol: String {
        switch model.phase {
        case .failed: "lock.trianglebadge.exclamationmark.fill"
        case .unlocking: "touchid"
        case .starting: "key.fill"
        case .locked, .unlocked: "lock.fill"
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.phase {
        case .starting:
            ProgressView()
                .controlSize(.small)
        case .unlocking:
            ProgressView()
                .controlSize(.small)
                .frame(height: 36)
        case .failed:
            HStack(spacing: Theme.Spacing.s) {
                Button("Privacy & Security…") { model.windows.showSettings(.privacy) }
                    .buttonStyle(.subtle)
                    .controlSize(.large)
                Button("Try Again") { Task { await model.reopenVault(interactive: true) } }
                    .buttonStyle(.brandFilled)
                    .controlSize(.large)
            }
        case .locked, .unlocked:
            Button {
                Task { await model.unlock() }
            } label: {
                Label(model.vaultStatus.requiresUserPresence ? "Unlock with Touch ID" : "Unlock",
                      systemImage: model.vaultStatus.requiresUserPresence ? "touchid" : "lock.open")
            }
            .buttonStyle(.brandFilled)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.Spacing.s) {
            StatusPill(text: model.vaultStatus.hardwareBound ? "Secure Enclave" : "Keychain",
                       systemImage: model.vaultStatus.hardwareBound ? "cpu" : "key",
                       tint: Theme.brand)
            Text(VaultStatus.algorithmDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var backdrop: some View {
        RadialGradient(
            colors: [(isFailed ? Theme.hex(0xEF4444) : Theme.brand).opacity(0.12), .clear],
            center: UnitPoint(x: 0.5, y: 0.38), startRadius: 0, endRadius: 420)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}
