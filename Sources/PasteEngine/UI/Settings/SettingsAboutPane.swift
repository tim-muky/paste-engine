import AppKit
import SwiftUI

/// Settings › About: icon, version, what makes Paste Engine different, small print.
struct SettingsAboutPane: View {
    let model: AppModel

    var body: some View {
        SettingsPane {
            header

            SettingsGroup {
                highlight("lock.shield.fill", .green, "Encrypted on device",
                          "Sealed per item with a key only this Mac can unlock.")
                highlight("doc.on.clipboard.fill", .indigo, "Clipboard + Prompts",
                          "Your history and your best AI prompts, one keystroke away.")
                highlight("wand.and.sparkles", .purple, "Autonomous",
                          "Sorts, cleans up, spots prompts and hides secrets — all by itself.")
            }

            SettingsGroup(content: {
                SettingsRow("Encrypted vault", subtitle: displayPath(AppEnvironment.vaultDirectory),
                            singleLineSubtitle: true) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppEnvironment.vaultDirectory])
                    }
                }
                SettingsRow("Welcome tour", subtitle: "Permissions, shortcuts and how the vault works.") {
                    Button("Show Tour") { model.windows.showOnboarding() }
                }
            }, footer: {
                VStack(spacing: 3) {
                    Text("No accounts, no cloud, no tracking — nothing you copy ever leaves this Mac.")
                    Text("© 2026 Paste Engine · Made for macOS Tahoe")
                        .foregroundStyle(.tertiary)
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.Spacing.m)
            })
        }
    }

    private var header: some View {
        VStack(spacing: Theme.Spacing.s) {
            SettingsAppIcon(size: 104)
                .shadow(color: Theme.hex(0x2A1F7A).opacity(0.18), radius: 14, y: 7)
                .padding(.bottom, Theme.Spacing.xs)
            Text(AppEnvironment.appName)
                .font(.system(size: 26, weight: .bold))
            Text(versionString)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text("Your clipboard and AI prompts — encrypted on this Mac.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, Theme.Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Theme.Spacing.m)
        .padding(.bottom, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    private func highlight(_ symbol: String, _ tint: Color, _ title: String, _ detail: String) -> some View {
        SettingsRow(title, subtitle: detail, icon: symbol, iconTint: tint)
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "1.0"
        if let build = info["CFBundleVersion"] as? String, !build.isEmpty, build != short {
            return "Version \(short) (\(build))"
        }
        return "Version \(short)"
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
