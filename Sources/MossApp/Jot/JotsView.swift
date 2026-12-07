import SwiftUI
import MossCore

/// Jot mode: today's jots and everything Moss filed. (Placeholder.)
struct JotsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View { Text("Jots").frame(maxWidth: .infinity, maxHeight: .infinity) }
}
