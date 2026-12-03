import SwiftUI
// Stand-in used by scripts/ui-snapshot.sh while the real Library UI is being built.
struct LibraryView: View {
    let model: AppModel
    var body: some View { Text("Library (stub)").frame(minWidth: 820, minHeight: 520) }
}
@MainActor enum LibrarySnapshots {
    static func shots(_ model: AppModel) -> [SnapshotShot] { [] }
}
enum LibraryFileIcons {
    static func purge() {}
}
