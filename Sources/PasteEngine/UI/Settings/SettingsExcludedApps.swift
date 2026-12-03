import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Rows of excluded apps (icon, name, remove) plus "Add App…" and "Add Running App" controls.
/// Lives inside a Form section.
struct SettingsExcludedAppsList: View {
    @Bindable var preferences: Preferences
    @State private var showsUninstalled = false

    var body: some View {
        let ids = preferences.excludedBundleIDs
        let installed = ids.filter { SettingsAppInfo.lookup($0).isInstalled }
        let missing = ids.filter { !SettingsAppInfo.lookup($0).isInstalled }

        if ids.isEmpty {
            SettingsRow("No excluded apps", subtitle: "Copies from every app are recorded.")
        }
        ForEach(installed, id: \.self) { bundleID in
            SettingsExcludedAppRow(bundleID: bundleID) { remove(bundleID) }
        }
        if !missing.isEmpty {
            SettingsExcludedMissingRow(bundleIDs: missing, isExpanded: $showsUninstalled)
            if showsUninstalled {
                ForEach(missing, id: \.self) { bundleID in
                    SettingsExcludedAppRow(bundleID: bundleID) { remove(bundleID) }
                        .transition(.opacity)
                }
            }
        }
        HStack(spacing: Theme.Spacing.s) {
            Button("Add App…", action: chooseApps)
            SettingsRunningAppsMenu(excluded: preferences.excludedBundleIDs) { bundleID in
                add([bundleID])
            }
            Spacer(minLength: 0)
            if !Preferences.defaultExcludedBundleIDs.allSatisfy(preferences.excludedBundleIDs.contains) {
                Button("Restore Defaults") {
                    withAnimation(Theme.Motion.snappy) {
                        let custom = preferences.excludedBundleIDs.filter { !Preferences.defaultExcludedBundleIDs.contains($0) }
                        preferences.excludedBundleIDs = Preferences.defaultExcludedBundleIDs + custom
                    }
                }
                .buttonStyle(.brandLink)
                .font(.system(size: 11))
                .help("Adds back the password managers that are excluded out of the box.")
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, 10)
    }

    private func remove(_ bundleID: String) {
        withAnimation(Theme.Motion.snappy) {
            preferences.excludedBundleIDs.removeAll { $0 == bundleID }
        }
    }

    private func add(_ bundleIDs: [String]) {
        let own = Bundle.main.bundleIdentifier
        let fresh = bundleIDs.filter { $0 != own && !preferences.excludedBundleIDs.contains($0) }
        guard !fresh.isEmpty else { return }
        withAnimation(Theme.Motion.snappy) {
            preferences.excludedBundleIDs.append(contentsOf: fresh)
        }
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Exclude"
        panel.message = "Choose apps whose copies Paste Engine should never record."
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        add(panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier })
    }
}

// MARK: - Row

private struct SettingsExcludedAppRow: View {
    let bundleID: String
    let onRemove: () -> Void

    var body: some View {
        let info = SettingsAppInfo.lookup(bundleID)
        HStack(spacing: Theme.Spacing.m) {
            AppIconView(bundleID: bundleID, size: 26)
                .opacity(info.isInstalled ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(info.isInstalled ? bundleID : "Not installed")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button(action: onRemove) {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.hoverIcon(size: 24))
            .help("Stop excluding \(info.name)")
            .accessibilityLabel(Text("Remove \(info.name)"))
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Not-installed summary

/// One quiet row standing in for excluded apps that aren't installed (mostly the default password
/// managers), expandable to manage them individually.
private struct SettingsExcludedMissingRow: View {
    let bundleIDs: [String]
    @Binding var isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SettingsRow(
            bundleIDs.count == 1 ? "1 app not installed" : "\(bundleIDs.count) apps not installed",
            subtitle: "\(namesSummary) — excluded automatically if you install them.",
            icon: "square.dashed",
            iconTint: .gray
        ) {
            Button {
                withAnimation(reduceMotion ? nil : Theme.Motion.smooth) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 3) {
                    Text(isExpanded ? "Hide" : "Show")
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
            }
            .buttonStyle(.brandLink)
            .font(.system(size: 12))
            .accessibilityLabel(Text(isExpanded ? "Hide apps that aren't installed" : "Show apps that aren't installed"))
        }
    }

    private var namesSummary: String {
        var seen = Set<String>()
        let names = bundleIDs.map { SettingsAppInfo.lookup($0).name }.filter { seen.insert($0).inserted }
        let shown = names.prefix(3).joined(separator: ", ")
        return names.count > 3 ? "\(shown) and \(names.count - 3) more" : shown
    }
}

// MARK: - Running apps menu

private struct SettingsRunningAppsMenu: View {
    let excluded: [String]
    let onPick: (String) -> Void

    /// Cached so re-renders of the pane never enumerate processes or copy icons.
    @State private var apps: [RunningApp] = []

    var body: some View {
        Menu("Add Running App") {
            if apps.isEmpty {
                Text("No other apps are running")
            }
            ForEach(apps, id: \.bundleID) { app in
                Button {
                    onPick(app.bundleID)
                } label: {
                    Label {
                        Text(app.name)
                    } icon: {
                        Image(nsImage: app.icon)
                    }
                }
            }
        }
        .fixedSize()
        .task(id: excluded) { apps = runningApps() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            apps = runningApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            apps = runningApps()
        }
    }

    private struct RunningApp {
        let bundleID: String
        let name: String
        let icon: NSImage
    }

    @MainActor
    private func runningApps() -> [RunningApp] {
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> RunningApp? in
                guard let id = app.bundleIdentifier, id != own, !excluded.contains(id), seen.insert(id).inserted
                else { return nil }
                let icon = (app.icon?.copy() as? NSImage) ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
                icon.size = NSSize(width: 16, height: 16)
                return RunningApp(bundleID: id, name: app.localizedName ?? id, icon: icon)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// MARK: - App names

/// Resolves display names for bundle identifiers (cached), with friendly names for the default
/// password managers even when they aren't installed.
@MainActor
enum SettingsAppInfo {
    struct Info {
        let name: String
        let isInstalled: Bool
    }

    private static var cache: [String: Info] = [:]

    private static let knownNames: [String: String] = [
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords",
        "com.1password.1password": "1Password",
        "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden",
        "org.keepassxc.keepassxc": "KeePassXC",
        "com.lastpass.LastPass": "LastPass",
        "com.dashlane.dashlanephonefinal": "Dashlane",
        "com.dashlane.Dashlane": "Dashlane",
        "in.sinew.Enpass-Desktop": "Enpass",
        "com.nordsec.nordpass": "NordPass",
        "me.proton.pass.electron": "Proton Pass",
    ]

    /// Forget cached names (apps may have been installed or removed since).
    static func purge() {
        cache.removeAll()
    }

    static func lookup(_ bundleID: String) -> Info {
        if let cached = cache[bundleID] { return cached }
        let installedName = AppIconView.appName(forBundleID: bundleID)
        let info = Info(name: installedName ?? knownNames[bundleID] ?? bundleID, isInstalled: installedName != nil)
        cache[bundleID] = info
        return info
    }
}
