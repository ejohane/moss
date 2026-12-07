import SwiftUI
import MossCore
struct LibraryView: View { var route: LibraryRoute; var body: some View { Text("Library") } }
struct QuickOpenView: View { var body: some View { Text("Quick open") } }
struct ImportPreviewView: View { var drafts: AppModel.ImportDrafts; var body: some View { Text("Import") } }
struct SettingsView: View { var body: some View { Text("Settings") } }
