import SwiftUI
import MossCore

/// A plain, fast library: notes, people, projects and the activity log. Not a file manager.
struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    var route: LibraryRoute
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch route {
            case .jots: JotsView()
            case .writing: list(title: "Writing", notes: notes(.note))
            case .people: entities(title: "People", kind: .person)
            case .topics: entities(title: "Projects", kind: .topic)
            case .activity: ActivityView()
            case .entity(let id): EntityPage(id: id)
            }
        }
        .padding(EdgeInsets(top: 28, leading: 40, bottom: 0, trailing: 72))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func notes(_ kind: NoteKind) -> [Note] {
        _ = model.revision
        let all = model.moss?.index.notes(kind: kind, sortBy: "modified", limit: 2000) ?? []
        guard !filter.isEmpty else { return all }
        if let hits = model.moss?.index.search(filter) { return hits.map(\.note).filter { $0.kind == kind } }
        return all
    }

    func header(_ title: String, count: Int) -> some View {
        HStack(alignment: .bottom) {
            Text(title).font(Theme.sans(30, .bold)).tracking(-0.6)
            Text("\(count)").font(Theme.sans(13)).foregroundStyle(Theme.bark).padding(.bottom, 6)
            Spacer()
            TextField("filter", text: $filter).textFieldStyle(.plain).font(Theme.sans(14)).frame(width: 220)
                .padding(.horizontal, 10).padding(.vertical, 6).overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border))
        }
        .padding(.bottom, 22)
    }

    func list(title: String, notes: [Note]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(title, count: notes.count)
            HStack { Spacer(); Button("New note") { Task { await model.newNote() } }.buttonStyle(QuietButton(filled: true)) }.padding(.bottom, 10)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(notes) { n in NoteListRow(note: n) }
                }
            }
        }
    }

    func entities(title: String, kind: NoteKind) -> some View {
        let list = (kind == .person ? model.people : model.topics).filter { filter.isEmpty || Fuzzy.score(filter, $0.name) > 0 }
        return VStack(alignment: .leading, spacing: 0) {
            header(title, count: list.count)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { e in
                        Button { model.route = .entity(e.id) } label: {
                            HStack {
                                Text(e.name).font(Theme.sans(15, .semibold)).foregroundStyle(e.author == .you ? Theme.stone : Theme.moss)
                                Text(e.aliases.filter { $0 != e.name.lowercased() && $0 != e.slug }.joined(separator: ", ")).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                                Spacer()
                                Text("\(model.moss?.index.notes(linkedTo: e.id, limit: 999).count ?? 0) notes").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                            }
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
                    }
                }
            }
        }
    }
}

struct NoteListRow: View {
    @EnvironmentObject var model: AppModel
    var note: Note
    var body: some View {
        Button { model.openNote(note.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title).font(Theme.sans(15, .semibold)).foregroundStyle(note.author == .you ? Theme.stone : Theme.moss).lineLimit(1)
                    if let s = model.moss?.vault.sidecar(note.id).summary?.text {
                        Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.moss).lineLimit(1)
                    } else {
                        Text(Today.quote(from: note)).font(Theme.sans(12.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                    }
                }
                Spacer()
                Text("\(note.words.formatted()) words · \(note.modified.formatted(.relative(presentation: .named)))").font(Theme.sans(12)).foregroundStyle(Theme.bark)
            }
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }
}

/// A person or project: their notes, open promises, upcoming meetings.
struct EntityPage: View {
    @EnvironmentObject var model: AppModel
    var id: String

    var body: some View {
        let idx = model.moss?.index
        let e = idx?.entity(id: id)
        let notes = idx?.notes(linkedTo: id, includeSuggested: true, limit: 200) ?? []
        let open = (idx?.promises(status: [.open, .suggested]) ?? []).filter { p in
            guard let c = p.counterpart, let e else { return false }
            return idx?.entity(alias: c, kind: e.kind)?.id == e.id
        }
        let _ = model.revision
        return ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(e?.kind == .person ? "person" : "project").font(Theme.sans(13)).foregroundStyle(Theme.bark)
                    Text(e?.name ?? "Unknown").font(Theme.sans(30, .bold)).tracking(-0.6)
                    if let e, !e.aliases.isEmpty {
                        Text("also " + e.aliases.joined(separator: ", ")).font(Theme.sans(13)).foregroundStyle(Theme.bark)
                    }
                    if e?.author != .you {
                        MossText(text: "Moss created this page when you first mentioned them. It becomes yours when you edit it.", size: 12)
                    }
                }
                if !open.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: "open promises")
                        ForEach(open) { p in PromiseRow(p: p) }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    SectionLabel(text: "notes").padding(.bottom, 6)
                    if notes.isEmpty { Text("Nothing yet.").foregroundStyle(Theme.bark) }
                    ForEach(notes) { n in
                        let link = idx?.links(from: n.id).first { $0.to == id }
                        HStack(alignment: .firstTextBaseline) {
                            NoteListRow(note: n)
                            if link?.status == .suggested {
                                Button("keep") { Task { await model.run("link.accept", ["note": .string(n.id), "to": .string(id)]) } }
                                    .buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.moss)
                                Button("not this") { Task { await model.run("link.dismiss", ["note": .string(n.id), "to": .string(id)]) } }
                                    .buttonStyle(.plain).font(Theme.sans(12)).foregroundStyle(Theme.bark)
                            }
                        }
                    }
                }
                if let e {
                    Button("Open \(e.kind == .person ? "person" : "project") file") { model.openNote(e.id) }.buttonStyle(QuietButton())
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
        }
    }
}

/// Every change, with who did it and why. Any line can be undone.
struct ActivityView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        let _ = model.revision
        let entries = model.moss?.log.entries(limit: 300) ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom) {
                Text("Activity").font(Theme.sans(30, .bold)).tracking(-0.6)
                Spacer()
                Text("Everything Moss, you, and agents did. Undo any line.").font(Theme.sans(13)).foregroundStyle(Theme.bark)
            }
            .padding(.bottom, 22)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(e.time.formatted(date: .abbreviated, time: .shortened)).font(Theme.sans(12)).foregroundStyle(Theme.bark).frame(width: 150, alignment: .leading)
                            Text(e.actor == .moss ? "moss" : e.actor == .agent ? (e.process ?? "agent") : e.actor == .system ? "system" : "you")
                                .font(Theme.mono(11.5)).foregroundStyle(e.actor.isAI ? Theme.moss : Theme.bark).frame(width: 70, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(e.summary).font(Theme.sans(14)).foregroundStyle(e.actor.isAI ? Theme.moss : Theme.stone).strikethrough(e.undone, color: Theme.bark)
                                if let r = e.reason { Text(r).font(Theme.sans(12)).foregroundStyle(Theme.bark) }
                            }
                            Spacer()
                            Text(e.id).font(Theme.mono(11)).foregroundStyle(Theme.syntax)
                            if e.inverse != nil && !e.undone && e.undoes == nil {
                                Button("Undo") { Task { await model.undo(e.id) } }.buttonStyle(.plain).font(Theme.sans(12, .semibold)).foregroundStyle(Theme.ink3)
                            } else if e.undone {
                                Text("undone").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                            }
                        }
                        .padding(.vertical, 9)
                        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
                    }
                }
            }
        }
    }
}

// MARK: - Quick open (⌘K)

struct QuickOpenView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable { let id: String; let title: String; let detail: String; let kind: String; let action: () -> Void }

    var items: [Item] {
        guard let moss = model.moss else { return [] }
        var out: [(Item, Int)] = []
        let q = query.trimmingCharacters(in: .whitespaces)
        for e in moss.index.entities() {
            let s = q.isEmpty ? 1 : Fuzzy.score(q, e.name)
            if s > 0 { out.append((Item(id: "e" + e.id, title: e.name, detail: e.kind == .person ? "person" : "project", kind: "entity", action: { model.route = .entity(e.id) }), s + 5)) }
        }
        let notes = q.isEmpty ? moss.index.notes(sortBy: "modified", limit: 30) : moss.index.notes(limit: 3000).filter { Fuzzy.score(q, $0.title) > 0 }
        for n in notes.prefix(60) where n.kind != .person && n.kind != .topic {
            out.append((Item(id: "n" + n.id, title: n.title, detail: n.path, kind: n.kind.rawValue, action: { model.openNote(n.id) }), q.isEmpty ? 2 : Fuzzy.score(q, n.title) + 3))
        }
        if q.count >= 2 {
            for h in moss.index.search(q, limit: 15) where !out.contains(where: { $0.0.id == "n" + h.note.id }) {
                out.append((Item(id: "s" + h.note.id, title: h.note.title, detail: h.snippet.replacingOccurrences(of: "\n", with: " "), kind: "match", action: { model.openNote(h.note.id) }), 2))
            }
        }
        for s in moss.specs where !s.hidden && s.actors.contains(.you) {
            let sc = q.isEmpty ? 0 : Fuzzy.score(q, s.name)
            if sc > 0 { out.append((Item(id: "c" + s.name, title: "/" + s.name, detail: s.summary, kind: "command", action: { model.mode = .today; model.route = nil }), sc)) }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(14).map(\.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Find a note, person, project or command", text: $query)
                .textFieldStyle(.plain).font(Theme.sans(18)).padding(18).focused($focused)
                .onSubmit { open(selected) }
                .onKeyPress(.downArrow) { selected = min(selected + 1, items.count - 1); return .handled }
                .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                .onKeyPress(.escape) { dismiss(); return .handled }
                .onChange(of: query) { selected = 0 }
            Theme.rule.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 12) {
                            Text(item.title).font(Theme.sans(14, .medium)).lineLimit(1)
                            Text(item.detail).font(Theme.sans(12)).foregroundStyle(Theme.bark).lineLimit(1)
                            Spacer()
                            Text(item.kind).font(Theme.sans(11)).foregroundStyle(Theme.bark)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(i == selected ? Theme.lichen : .clear)
                        .contentShape(Rectangle())
                        .onTapGesture { open(i) }
                    }
                }
            }
            .frame(height: 380)
        }
        .frame(width: 640)
        .background(Theme.paper)
        .onAppear { focused = true }
    }

    func open(_ i: Int) {
        guard let item = items[safe: i] else { return }
        dismiss()
        item.action()
    }
}

// MARK: - Screenshot import preview

struct ImportPreviewView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var drafts: AppModel.ImportDrafts

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let first = drafts.drafts.first!.start, last = drafts.drafts.map(\.end).max()!
            MossText(text: "\(drafts.drafts.count) meeting\(drafts.drafts.count == 1 ? "" : "s") found, \(Today.clock(first)) to \(Today.clock(last))", size: 18)
            Text("Read \(drafts.via == "on-device" ? "on this Mac" : "with \(drafts.via)"). Nothing is added until you accept; it can be undone in one step.")
                .font(Theme.sans(12)).foregroundStyle(Theme.bark)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(drafts.drafts, id: \.self) { d in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("\(Today.clock(d.start))–\(Today.clock(d.end))").font(Theme.sans(13)).foregroundStyle(Theme.bark).frame(width: 100, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.title).font(Theme.sans(15, .semibold))
                            if !d.attendees.isEmpty { Text(d.attendees.joined(separator: ", ")).font(Theme.sans(12)).foregroundStyle(Theme.ink2) }
                        }
                    }
                    .padding(.vertical, 9)
                    .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.importDrafts = nil; dismiss() }.buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
                Button("Add \(drafts.drafts.count) meetings ⏎") { Task { await model.commitImport() } }.buttonStyle(QuietButton(filled: true)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
        .background(Theme.paper)
    }
}
