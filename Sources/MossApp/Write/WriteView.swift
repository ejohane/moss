import SwiftUI
import MossCore

/// Write mode. (Placeholder: replaced by the TextKit 2 editor.)
struct WriteHome: View {
    @EnvironmentObject var model: AppModel
    var body: some View { Text(model.openNoteID ?? "No note open").frame(maxWidth: .infinity, maxHeight: .infinity) }
}

struct WriteToolbarAccessory: View {
    var body: some View { EmptyView() }
}
