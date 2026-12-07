import SwiftUI
import MossCore

/// The small fuzzy picker that opens after typing `[[`. Choosing inserts `[[Title]]`; nothing else changes.
@MainActor
final class LinkPickerModel: ObservableObject {
    struct Item: Identifiable, Hashable {
        var id: String
        var title: String
        var kind: String
    }

    private var all: [Item] = []
    @Published private(set) var items: [Item] = []
    @Published var selection = 0
    var onChoose: ((Item) -> Void)?

    var query = "" {
        didSet { filter() }
    }

    var selected: Item? { items.indices.contains(selection) ? items[selection] : nil }

    func load(model: AppModel?, excluding: String?) {
        guard let moss = model?.moss else { all = []; return }
        var out: [Item] = []
        var seen: Set<String> = []
        for e in moss.index.entities() where !seen.contains(e.name.lowercased()) {
            seen.insert(e.name.lowercased())
            out.append(Item(id: e.id, title: e.name, kind: e.kind == .person ? "person" : "topic"))
        }
        for n in moss.index.notes(sortBy: "modified", limit: 2000) where n.kind != .jot && n.kind != .person && n.kind != .topic && n.id != excluding {
            guard !seen.contains(n.title.lowercased()) else { continue }
            seen.insert(n.title.lowercased())
            out.append(Item(id: n.id, title: n.title, kind: n.kind.rawValue))
        }
        all = out
        filter()
    }

    func move(_ d: Int) {
        guard !items.isEmpty else { return }
        selection = (selection + d + items.count) % items.count
    }

    private func filter() {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        if q.isEmpty {
            items = Array(all.prefix(8))
        } else {
            items = all.compactMap { i in Self.score(q, i.title.lowercased()).map { (i, $0) } }
                .sorted { $0.1 > $1.1 }
                .prefix(8).map(\.0)
        }
        selection = 0
    }

    /// Subsequence match; rewards prefixes, word starts and runs.
    static func score(_ q: String, _ s: String) -> Int? {
        if s.hasPrefix(q) { return 1000 - s.count }
        if s.contains(q) { return 600 - s.count }
        var score = 0
        var si = s.startIndex
        var prev: Character = " "
        var run = 0
        for qc in q {
            var found = false
            while si < s.endIndex {
                let c = s[si]
                let before = prev
                prev = c
                si = s.index(after: si)
                if c == qc {
                    run += 1
                    score += 10 + run * 5 + (before == " " || before == "-" ? 15 : 0)
                    found = true
                    break
                }
                run = 0
            }
            if !found { return nil }
        }
        return score - s.count
    }
}

struct LinkPickerView: View {
    @ObservedObject var model: LinkPickerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.items.isEmpty {
                Text("No matching notes, people or topics").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                    .padding(10)
            }
            ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                HStack(spacing: 8) {
                    Text(item.title).font(Theme.mono(13)).foregroundStyle(Theme.stone).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(item.kind).font(Theme.sans(11)).foregroundStyle(Theme.bark)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 4).fill(i == model.selection ? Theme.lichen : Color.clear))
                .contentShape(Rectangle())
                .onTapGesture { model.onChoose?(item) }
            }
        }
        .padding(6)
        .frame(width: 300, alignment: .leading)
        .background(Theme.paper)
    }
}
