import SwiftUI
import MossCore

/// Jot mode: the jot line, then every jot by day, newest first, with what Moss filed it under.
struct JotsView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var composer = JotComposer()
    @State private var groups: [JotDay] = []
    @State private var days = 14
    @State private var hasMore = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    SectionLabel(text: "today's jots")
                    Spacer()
                    Text("Filed by Moss · undo any time").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                }
                .padding(.bottom, 14)

                inlineField.padding(.bottom, 36)

                if groups.isEmpty {
                    Text("Nothing jotted yet. Press ⌥Space from any app, type, Return.")
                        .font(Theme.sans(14)).foregroundStyle(Theme.bark)
                }
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(g.label).font(Theme.sans(12, .medium)).foregroundStyle(Theme.bark).tracking(0.24)
                            .padding(.bottom, 10)
                        ForEach(g.rows) { row in
                            JotRowView(row: row)
                        }
                    }
                    .padding(.bottom, 30)
                }
                if hasMore {
                    Text("Loading earlier jots…").font(Theme.sans(12)).foregroundStyle(Theme.bark)
                        .onAppear { days += 14 }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 36)
            .padding(.bottom, 80)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .onAppear {
            composer.model = model
            load()
        }
        .onChange(of: model.revision) { load(); composer.invalidateEntities() }
        .onChange(of: days) { load() }
    }

    private var inlineField: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "pencil.line")
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.moss)
                    .frame(width: 18, height: 22)
                ZStack(alignment: .topLeading) {
                    if composer.text.isEmpty {
                        Text("What's on your mind?").font(Theme.sans(17)).foregroundStyle(Theme.syntax).allowsHitTesting(false)
                    }
                    JotInput(composer: composer, fontSize: 17, autofocus: true)
                        .frame(height: composer.textHeight)
                }
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            JotChipsRow(chips: composer.chips).padding(.leading, 30)
        }
    }

    // MARK: data

    private func load() {
        guard let moss = model.moss else { groups = []; return }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: Date()))!
        let idx = moss.index
        let notes = idx.notes(kind: .jot, since: start, limit: 5000)
        let entities = Dictionary(idx.entities().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var byDay: [Date: [JotRow]] = [:]
        for n in notes {
            byDay[cal.startOfDay(for: n.created), default: []].append(JotRow.build(n, idx: idx, entities: entities))
        }
        groups = byDay.keys.sorted(by: >).map { d in
            JotDay(id: d, label: Self.dayLabel(d), rows: byDay[d]!.sorted { $0.time > $1.time })
        }
        hasMore = idx.count(kind: .jot) > notes.count && idx.notes(kind: .jot, until: start, limit: 1).count > 0
    }

    static func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: Date()) ? "EEEE, MMMM d" : "EEEE, MMMM d, yyyy"
        return f.string(from: d)
    }
}

struct JotDay: Identifiable {
    var id: Date
    var label: String
    var rows: [JotRow]
}

struct JotRow: Identifiable, Hashable {
    struct Filed: Identifiable, Hashable {
        var id: String { entityID + (promise ? "-promise" : "") }
        var entityID: String
        var label: String
        var byMoss: Bool        // suggested or filed by AI: moss green
        var suggested: Bool     // still waiting for you: Accept / Dismiss
        var reason: String?
        var promise = false
    }
    var id: String
    var time: Date
    var text: String
    var author: Author
    var filed: [Filed]

    static func build(_ n: Note, idx: Index, entities: [String: Entity]) -> JotRow {
        var filed: [Filed] = []
        var seen = Set<String>()
        for l in idx.links(from: n.id) where l.status != .dismissed && l.kind != "meeting" {
            guard let to = l.to, let e = entities[to], !seen.contains(to) else { continue }
            seen.insert(to)
            filed.append(Filed(entityID: e.id, label: "→ \(e.name)", byMoss: l.origin == .moss || l.status == .suggested,
                               suggested: l.status == .suggested, reason: l.reason))
        }
        let ps = idx.promises(noteID: n.id).filter { $0.status != .dismissed }
        if let p = ps.first {
            filed.append(Filed(entityID: p.id, label: "→ Promise", byMoss: p.origin != .you, suggested: false, reason: nil, promise: true))
        }
        return JotRow(id: n.id, time: n.created, text: n.body.trimmingCharacters(in: .whitespacesAndNewlines), author: n.author, filed: filed)
    }
}

struct JotRowView: View {
    @EnvironmentObject var model: AppModel
    var row: JotRow
    @State private var hover = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(Self.clock(row.time))
                .font(Theme.sans(12)).foregroundStyle(Theme.bark).monospacedDigit()
                .frame(width: 56, alignment: .leading)
            Text(row.text)
                .font(Theme.sans(15))
                .foregroundStyle(row.author == .you ? Theme.stone : Theme.moss)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { model.route = nil; model.openNote(row.id) }
            if !row.filed.isEmpty {
                HStack(spacing: 10) {
                    ForEach(row.filed) { f in JotFiledChip(noteID: row.id, filed: f) }
                }
                .padding(.leading, 16)
            }
        }
        .padding(.vertical, 9)
        .background(alignment: .leading) {
            Rectangle().fill(hover ? Theme.rule.opacity(0.6) : .clear).padding(.horizontal, -12).padding(.vertical, 1)
        }
        .onHover { hover = $0 }
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm"
        return f.string(from: d)
    }
}

/// "→ Priya Shah": ink when you typed it, moss green when Moss filed it. Suggestions open a hover with Accept / Dismiss.
struct JotFiledChip: View {
    @EnvironmentObject var model: AppModel
    var noteID: String
    var filed: JotRow.Filed
    @State private var chipHover = false
    @State private var popHover = false
    @State private var showPop = false

    var body: some View {
        Text(filed.label)
            .font(Theme.sans(12))
            .foregroundStyle(filed.byMoss ? Theme.moss : Theme.ink2)
            .underline(filed.suggested, pattern: .dot, color: Theme.moss.opacity(0.5))
            .lineLimit(1)
            .fixedSize()
            .onHover { h in
                chipHover = h
                guard filed.byMoss, !filed.promise else { return }
                if h { showPop = true } else { closeSoon() }
            }
            .onTapGesture { if filed.byMoss && !filed.promise { showPop.toggle() } }
            .popover(isPresented: $showPop, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(filed.suggested ? "Moss suggests filing this under" : "Moss filed this under")
                        .font(Theme.sans(11, .medium)).foregroundStyle(Theme.bark)
                    Text(filed.label.replacingOccurrences(of: "→ ", with: "")).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.stone)
                    if let r = filed.reason, !r.isEmpty {
                        Text(r).font(Theme.sans(13)).foregroundStyle(Theme.stone).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if filed.suggested {
                            Button("Accept") { act("link.accept") }.buttonStyle(QuietButton(filled: true))
                        }
                        Button("Dismiss") { act("link.dismiss") }.buttonStyle(QuietButton())
                    }
                }
                .padding(14)
                .frame(width: 260, alignment: .leading)
                .background(Theme.paper)
                .onHover { h in popHover = h; if !h { closeSoon() } }
            }
    }

    private func closeSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            if !chipHover && !popHover { showPop = false }
        }
    }

    private func act(_ cmd: String) {
        showPop = false
        Task { await model.run(cmd, ["note": .string(noteID), "to": .string(filed.entityID)], toastOnSuccess: true) }
    }
}
