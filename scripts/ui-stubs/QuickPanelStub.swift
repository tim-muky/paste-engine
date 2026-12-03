import SwiftUI
// Stand-in used by scripts/ui-snapshot.sh while the real QuickPanel UI is being built.
struct QuickPanelView: View {
    let model: AppModel
    let state: QuickPanelState
    var body: some View { Text("Quick Panel (stub)").frame(width: 780, height: 500) }
}
@MainActor enum QuickPanelSnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] { [] }
}
@MainActor enum QuickPanelSelfTests {
    static func run() async -> [SelfTestResult] { [] }
}
enum QuickPanelFileIcons {
    static func purge() {}
}
