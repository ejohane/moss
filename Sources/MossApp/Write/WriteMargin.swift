import SwiftUI
import MossCore

/// The margin is AI's: summary, suggested links and promises, and proposed edits, in moss green beside the column.
/// Nothing here ever enters the document; accepting a proposal goes through `note.accept_proposal` as your edit.
struct MarginData: Equatable {
    struct LinkSuggestion: Equatable, Identifiable {
        var id: String { entityID }
        var entityID: String
        var name: String
        var kind: NoteKind
        var reason: String?
    }
    var summary: String?
    var links: [LinkSuggestion] = []
    var promises: [Promise] = []
    var proposals: [Sidecar.Proposal] = []

    var isEmpty: Bool { summary == nil && links.isEmpty && promises.isEmpty && proposals.isEmpty }

    static func load(_ moss: Moss, noteID: String) -> MarginData {
        let side = moss.vault.sidecar(noteID)
        var d = MarginData()
        d.summary = side.summary?.text
        let entities = Dictionary(moss.index.entities().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for l in moss.index.links(from: noteID) where l.status == .suggested {
            guard let to = l.to, let e = entities[to], !d.links.contains(where: { $0.entityID == to }) else { continue }
            d.links.append(.init(entityID: to, name: e.name, kind: e.kind, reason: l.reason))
        }
        d.promises = moss.index.promises(status: [.suggested], noteID: noteID)
        d.proposals = side.proposals
        return d
    }
}

struct WriteMargin: View {
    @EnvironmentObject var model: AppModel
    var noteID: String
    var data: MarginData
    var beforeAccept: () async -> Void
    @State private var diff: Sidecar.Proposal?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let s = data.summary {
                block("summary") { Text(s).font(Theme.sans(13)).foregroundStyle(Theme.moss).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            }
            if !data.links.isEmpty {
                block("links") {
                    ForEach(data.links) { l in
                        VStack(alignment: .leading, spacing: 4) {
                            Text((l.kind == .person ? "@" : "#") + l.name).font(Theme.sans(13, .medium)).foregroundStyle(Theme.moss)
                            if let r = l.reason, !r.isEmpty { Text(r).font(Theme.sans(12)).foregroundStyle(Theme.moss.opacity(0.8)).fixedSize(horizontal: false, vertical: true) }
                            actions(
                                ("Accept", { await model.run("link.accept", ["note": .string(noteID), "to": .string(l.entityID)]) }),
                                ("Dismiss", { await model.run("link.dismiss", ["note": .string(noteID), "to": .string(l.entityID)]) }))
                        }
                    }
                }
            }
            if !data.promises.isEmpty {
                block("promises") {
                    ForEach(data.promises) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(p.text).font(Theme.sans(13)).foregroundStyle(Theme.moss).fixedSize(horizontal: false, vertical: true)
                            actions(
                                ("Accept", { await model.run("promise.accept", ["id": .string(p.id)]) }),
                                ("Dismiss", { await model.run("promise.dismiss", ["id": .string(p.id)]) }))
                        }
                    }
                }
            }
            if !data.proposals.isEmpty {
                block("proposals") {
                    ForEach(data.proposals, id: \.id) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(p.by == "moss" ? "Moss" : "Copilot") proposed an edit: \(p.reason.isEmpty ? "no reason given" : p.reason)")
                                .font(Theme.sans(13)).foregroundStyle(Theme.moss).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 12) {
                                Button("View diff") { diff = p }.buttonStyle(MarginButton())
                                Button("Accept") { Task { await beforeAccept(); await model.run("note.accept_proposal", ["id": .string(noteID), "proposal": .string(p.id)], toastOnSuccess: true) } }
                                    .buttonStyle(MarginButton())
                                Button("Dismiss") { Task { await dismissProposal(p.id) } }.buttonStyle(MarginButton())
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $diff) { p in
            ProposalDiffView(proposal: p, current: currentBody()) { diff = nil }
        }
    }

    private func currentBody() -> String {
        guard let moss = model.moss, let n = moss.index.note(id: noteID) else { return "" }
        return moss.vault.loadNote(n.path)?.0.body ?? n.body
    }

    /// There is no dedicated dismiss command for proposals; the sidecar is restored without the proposal,
    /// through the same logged, undoable command the core uses for its own inverses.
    private func dismissProposal(_ id: String) async {
        guard let moss = model.moss else { return }
        var side = moss.vault.sidecar(noteID)
        side.proposals.removeAll { $0.id == id }
        guard let json = try? JSON.from(side) else { return }
        await model.run("sidecar.restore", ["id": .string(noteID), "sidecar": json])
    }

    private func block<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(Theme.sans(11, .medium)).foregroundStyle(Theme.moss.opacity(0.7)).tracking(0.3)
            content()
        }
    }

    private func actions(_ a: (String, () async -> RunOutcome?), _ b: (String, () async -> RunOutcome?)) -> some View {
        HStack(spacing: 12) {
            Button(a.0) { Task { _ = await a.1() } }.buttonStyle(MarginButton())
            Button(b.0) { Task { _ = await b.1() } }.buttonStyle(MarginButton())
        }
    }
}

extension Sidecar.Proposal: Identifiable {}

struct MarginButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.sans(12, .medium))
            .foregroundStyle(Theme.moss)
            .underline(true, color: Theme.moss.opacity(0.35))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// Line diff between the note as it is and the agent's proposal. Read-only.
struct ProposalDiffView: View {
    var proposal: Sidecar.Proposal
    var current: String
    var close: () -> Void

    enum Kind { case same, removed, added }
    struct Line: Identifiable { let id: Int; let kind: Kind; let text: String }

    var lines: [Line] {
        let old = current.components(separatedBy: "\n")
        let new = proposal.body.components(separatedBy: "\n")
        let d = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in d {
            switch c {
            case let .remove(o, _, _): removed.insert(o)
            case let .insert(o, _, _): inserted.insert(o)
            }
        }
        var out: [Line] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removed.contains(i) { out.append(Line(id: out.count, kind: .removed, text: old[i])); i += 1 }
            else if j < new.count, inserted.contains(j) { out.append(Line(id: out.count, kind: .added, text: new[j])); j += 1 }
            else {
                if i < old.count { out.append(Line(id: out.count, kind: .same, text: old[i])) }
                i += 1; j += 1
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(proposal.by == "moss" ? "Moss" : "Copilot") proposed: \(proposal.reason)").font(Theme.sans(13, .medium)).foregroundStyle(Theme.moss)
                Spacer()
                Button("Close", action: close).buttonStyle(QuietButton()).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines) { l in
                        HStack(alignment: .top, spacing: 8) {
                            Text(l.kind == .removed ? "−" : l.kind == .added ? "+" : " ").foregroundStyle(Theme.bark)
                            Text(l.text.isEmpty ? " " : l.text)
                                .foregroundStyle(l.kind == .removed ? Theme.bark : l.kind == .added ? Theme.moss : Theme.stone)
                                .strikethrough(l.kind == .removed, color: Theme.bark)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(Theme.mono(13))
                        .padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(l.kind == .added ? Theme.lichen.opacity(0.5) : Color.clear)
                    }
                }
                .textSelection(.enabled)
            }
        }
        .padding(20)
        .frame(width: 720, height: 540)
        .background(Theme.paper)
    }
}
