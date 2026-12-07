import Foundation
import Testing
@testable import MossCore

func tempVault() throws -> Moss {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("moss-test-\(UUID().uuidString)")
    return try Moss(root: dir)
}

func at(_ s: String) -> Date { Dates.parse(s)! }

let you = CommandContext(actor: .you)

@Suite("Store and front matter")
struct StoreTests {
    @Test func frontMatterRoundTripKeepsBodyBytes() {
        let body = "# Title\n\nSome text with --- dashes\n---\nand a rule.\n"
        var fm = FrontMatter()
        fm["id"] = "abc"; fm.setString("title", "A: title"); fm.setList("aliases", ["Priya S.", "priya"])
        let (parsed, rest) = FrontMatter.split(fm.rendered + body)
        #expect(rest == body)
        #expect(parsed?.string("title") == "A: title")
        #expect(parsed?.list("aliases") == ["Priya S.", "priya"])
    }

    @Test func fileWithoutFrontMatterIsAllBody() {
        let text = "just my words\n---\nnot front matter"
        let (fm, body) = FrontMatter.split(text)
        #expect(fm == nil)
        #expect(body == text)
    }

    @Test func jotIsSavedExactlyAsTyped() async throws {
        let m = try tempVault()
        let text = "  odd spacing,  [] Send @priya the RFC by Friday #ingestion-v2 !  "
        let o = try await m.run("jot.create", ["text": .string(text)], you)
        let path = o.result.output["path"]!.string!
        let (_, body) = FrontMatter.split(m.vault.read(path)!)
        #expect(body == text + "\n")
        #expect(path.hasPrefix("jots/"))
    }

    @Test func externalFilesNeverGetFrontMatter() async throws {
        let m = try tempVault()
        let original = "# Written in vim\n\nI'll send Priya the plan tomorrow.\n"
        try m.vault.write("notes/vim.md", original)
        try m.index.reindex()
        let n = try #require(m.index.note(path: "notes/vim.md"))
        _ = try await m.run("note.move", ["id": .string(n.id), "to": "archive"], CommandContext(actor: .moss))
        let moved = try #require(m.index.note(id: n.id))
        #expect(moved.path.hasPrefix("archive/"))
        #expect(m.vault.read(moved.path) == original)
    }
}

@Suite("Your words are the stone")
struct StoneTests {
    @Test func aiCannotEditYourText() async throws {
        let m = try tempVault()
        let o = try await m.run("note.create", ["title": "Plan", "body": "# Plan\n\nMy words.\n"], you)
        let id = o.result.output["id"]!.string!
        for actor in [Actor.moss, .agent] {
            await #expect(throws: MossError.self) {
                try await m.run("note.edit_body", ["id": .string(id), "body": "AI words"], CommandContext(actor: actor))
            }
        }
        #expect(m.index.note(id: id)!.body == "# Plan\n\nMy words.\n")
    }

    @Test func aiCannotTrashYourNotes() async throws {
        let m = try tempVault()
        let o = try await m.run("note.create", ["title": "Mine"], you)
        await #expect(throws: MossError.self) {
            try await m.run("note.trash", ["id": o.result.output["id"]!], CommandContext(actor: .agent))
        }
    }

    @Test func agentProposalOnlyAppliesWhenYouAccept() async throws {
        let m = try tempVault()
        let o = try await m.run("note.create", ["title": "Draft", "body": "draft one\n"], you)
        let id = o.result.output["id"]!.string!
        let p = try await m.run("note.propose_edit", ["id": .string(id), "body": "draft two\n", "reason": "tighten"], CommandContext(actor: .agent))
        #expect(m.index.note(id: id)!.body == "draft one\n")
        _ = try await m.run("note.accept_proposal", ["id": .string(id), "proposal": p.result.output["proposal"]!], you)
        #expect(m.index.note(id: id)!.body == "draft two\n")
        #expect(m.log.entries().first?.actor == .you)
    }

    /// The plan's guard: hash every human-written body before and after a full gardener run.
    @Test func fullGardenerRunChangesNoHumanBytes() async throws {
        let m = try tempVault()
        try await seed(m)
        let before = Dictionary(uniqueKeysWithValues: m.vault.markdownFiles().compactMap { p -> (String, String)? in
            guard let (n, _) = m.vault.loadNote(p), n.author == .you else { return nil }
            return (n.id, Text.hash(n.body, length: 16))
        })
        let replies = (0..<40).map { _ in #"{"links":[{"id":"x","reason":"r"}],"promises":[{"text":"Send the deck","owner":"me","due":"week"}],"id":"nope","quote":"q","reason":"r"}"# }
        let g = Gardener(moss: m, provider: ScriptedProvider(replies))
        for n in m.index.notes(limit: 1000) { _ = await g.tend(noteID: n.id); _ = await g.summarize(noteID: n.id) }
        for mt in m.index.meetings(from: .distantPast, to: .distantFuture) { _ = await g.prep(meetingID: mt.id, now: mt.start.addingTimeInterval(-300)) }
        _ = await g.resurface(now: at("2026-12-07T08:00"))
        _ = await g.tidy(now: at("2026-12-07T08:00"))
        let heuristic = Gardener(moss: m, provider: nil)
        for n in m.index.notes(limit: 1000) { _ = await heuristic.tend(noteID: n.id) }
        for (id, hash) in before {
            let n = try #require(m.index.note(id: id), "note \(id) disappeared")
            let (now, _) = try #require(m.vault.loadNote(n.path))
            #expect(Text.hash(now.body, length: 16) == hash, "body of \(n.path) changed")
        }
        #expect(m.log.entries().contains { $0.actor == .moss })
    }
}

@Suite("Act, then undo")
struct UndoTests {
    @Test func everyMutationIsLoggedWithAnInverse() async throws {
        let m = try tempVault()
        let o = try await m.run("jot.create", ["text": "hello @sam"], you)
        let e = try #require(o.entry)
        #expect(e.inverse != nil)
        #expect(m.vault.exists(o.result.output["path"]!.string!))
        _ = try await m.undo(e.id, actor: .you)
        #expect(!m.vault.exists(o.result.output["path"]!.string!))
        #expect(m.index.count(kind: .jot) == 0)
        #expect(m.log.entries().first { $0.id == e.id }?.undone == true)
    }

    @Test func undoLastAIActionLeavesYourActionsAlone() async throws {
        let m = try tempVault()
        _ = try await m.run("person.create", ["name": "Priya Shah"], you)
        let jot = try await m.run("jot.create", ["text": "talk to priya about caching"], you)
        let entries = await Gardener(moss: m, provider: nil).tend(noteID: jot.result.output["id"]!.string!)
        #expect(entries.count >= 1)
        let suggested = m.index.links(from: jot.result.output["id"]!.string!).filter { $0.status == .suggested }
        #expect(suggested.count == 1)
        _ = try await m.undo(nil, actor: .you, onlyAI: true)
        #expect(m.index.links(from: jot.result.output["id"]!.string!).filter { $0.status == .suggested }.isEmpty)
        #expect(m.index.count(kind: .jot) == 1)
    }

    @Test func notLikeThisIsRemembered() async throws {
        let m = try tempVault()
        let p = try await m.run("person.create", ["name": "Priya Shah"], you)
        let jot = try await m.run("jot.create", ["text": "priya might like this"], you)
        let jid = jot.result.output["id"]!.string!
        _ = await Gardener(moss: m, provider: nil).tend(noteID: jid)
        _ = try await m.run("link.dismiss", ["note": .string(jid), "to": p.result.output["id"]!], you)
        let again = await Gardener(moss: m, provider: nil).tend(noteID: jid)
        #expect(again.filter { $0.command == "link.suggest" }.isEmpty)
    }

    @Test func dryRunChangesNothing() async throws {
        let m = try tempVault()
        let o = try await m.run("jot.create", ["text": "x"], CommandContext(actor: .cli, dryRun: true))
        #expect(o.entry == nil)
        #expect(m.index.count() == 0)
    }
}

@Suite("Meetings")
struct MeetingTests {
    @Test func upsertIsIdempotentOnSourceAndExternalID() async throws {
        let m = try tempVault()
        let args: JSON = ["title": "Arch review", "start": "2026-12-07T11:00", "end": "2026-12-07T12:00", "attendees": ["Dana Okafor"], "source": "screenshot", "external_id": "x1"]
        _ = try await m.run("meeting.upsert", args, you)
        _ = try await m.run("meeting.upsert", args, you)
        #expect(m.index.meetings(from: at("2026-12-07"), to: at("2026-12-08")).count == 1)
    }

    @Test func updatingAMeetingKeepsYourNotes() async throws {
        let m = try tempVault()
        let o = try await m.run("meeting.upsert", ["title": "1:1", "start": "2026-12-07T09:30"], you)
        let id = o.result.output["id"]!.string!
        _ = try await m.run("note.edit_body", ["id": .string(id), "body": "my notes\n"], you)
        _ = try await m.run("meeting.update", ["id": .string(id), "title": "1:1 · Priya", "start": "2026-12-07T10:00"], CommandContext(actor: .agent))
        let n = try #require(m.index.note(id: id))
        #expect(n.body == "my notes\n")
        #expect(n.title == "1:1 · Priya")
    }

    @Test func attendeesMatchPeopleByAlias() async throws {
        let m = try tempVault()
        let p = try await m.run("person.create", ["name": "Priya Shah", "aliases": ["Priya S."]], you)
        let o = try await m.run("meeting.upsert", ["title": "1:1", "start": "2026-12-07T09:30", "attendees": ["Priya S."]], you)
        let links = m.index.links(from: o.result.output["id"]!.string!)
        #expect(links.contains { $0.to == p.result.output["id"]!.string! && $0.origin == .attendance })
    }

    @Test func heuristicParserReadsOutlookStyleText() {
        let day = at("2026-12-07")
        let lines: [MeetingImport.OCRLine] = [
            .init(text: "1:1 Priya Shah", x: 0.2, y: 0.10, height: 0.02),
            .init(text: "9:30 AM - 10:00 AM", x: 0.2, y: 0.12, height: 0.02),
            .init(text: "Priya Shah", x: 0.2, y: 0.14, height: 0.02),
            .init(text: "Architecture review · Ingestion v2  11:00 AM – 12:00 PM", x: 0.2, y: 0.30, height: 0.02),
            .init(text: "Platform staff sync", x: 0.2, y: 0.50, height: 0.02),
            .init(text: "1:00 - 1:45 PM", x: 0.2, y: 0.52, height: 0.02),
        ]
        let d = MeetingImport.parse(lines, day: day)
        #expect(d.count == 3)
        #expect(d[0].title == "1:1 Priya Shah" && Dates.clock(d[0].start) == "9:30" && Dates.clock(d[0].end) == "10:00")
        #expect(d[0].attendees == ["Priya Shah"])
        #expect(d[1].title.hasPrefix("Architecture review") && Dates.clock(d[1].start) == "11:00" && Dates.clock(d[1].end) == "12:00")
        #expect(Dates.clock(d[2].start) == "13:00" && Dates.clock(d[2].end) == "13:45")
    }

    @Test func importIsOneUndoableAction() async throws {
        let m = try tempVault()
        let o = try await m.run("meeting.import", ["drafts": [["title": "A", "start": "2026-12-07T09:00"], ["title": "B", "start": "2026-12-07T10:00"]]], you)
        #expect(m.index.meetings(from: at("2026-12-07"), to: at("2026-12-08")).count == 2)
        _ = try await m.undo(o.entry!.id, actor: .you)
        #expect(m.index.meetings(from: at("2026-12-07"), to: at("2026-12-08")).isEmpty)
    }
}

@Suite("Promises")
struct PromiseTests {
    @Test func bracketJotIsAPromiseWithDueBucket() async throws {
        let m = try tempVault()
        // Monday Dec 7 2026; Friday is this week
        _ = try await m.run("jot.create", ["text": "[] send @priya the RFC by Friday"], CommandContext(actor: .you, now: at("2026-12-07T10:00")))
        let p = try #require(m.index.promises().first)
        #expect(p.text == "send @priya the RFC by Friday")
        #expect(p.counterpart == "priya")
        #expect(Today.bucket(for: p, now: at("2026-12-07T10:00")) == .week)
        #expect(Today.bucket(for: p, now: at("2026-12-11T10:00")) == .today)
    }

    @Test func doneOnJotPromiseNeverEditsTheLine() async throws {
        let m = try tempVault()
        let o = try await m.run("jot.create", ["text": "[] book the dry run"], you)
        let path = o.result.output["path"]!.string!
        let before = m.vault.read(path)
        let p = try #require(m.index.promises().first)
        _ = try await m.run("promise.done", ["id": .string(p.id)], you)
        #expect(m.vault.read(path) == before)
        #expect(m.index.promise(id: p.id)?.status == .done)
    }

    @Test func taskBoxOnlyTheCheckboxChanges() async throws {
        let m = try tempVault()
        let body = "# Notes\n\n- [ ] Review Dana's RFC today\n- [ ] Other\n"
        let o = try await m.run("note.create", ["title": "Notes", "body": .string(body)], you)
        let p = try #require(m.index.promises().first { $0.text.hasPrefix("Review") })
        _ = try await m.run("promise.done", ["id": .string(p.id)], you)
        let after = m.index.note(id: o.result.output["id"]!.string!)!.body
        #expect(after == body.replacingOccurrences(of: "- [ ] Review", with: "- [x] Review"))
        await #expect(throws: MossError.self) {
            try await m.run("promise.reopen", ["id": .string(p.id)], CommandContext(actor: .moss))
        }
    }

    @Test func snoozeHidesUntilTomorrow() async throws {
        let m = try tempVault()
        _ = try await m.run("jot.create", ["text": "[] call the bank today"], CommandContext(actor: .you, now: at("2026-12-07T09:00")))
        let p = try #require(m.index.promises().first)
        _ = try await m.run("promise.snooze", ["id": .string(p.id)], CommandContext(actor: .you, now: at("2026-12-07T09:05")))
        let today = Today.build(m, now: at("2026-12-07T10:00"))
        #expect(today.promises.flatMap(\.items).isEmpty)
        let tomorrow = Today.build(m, now: at("2026-12-08T10:00"))
        #expect(tomorrow.promises.flatMap(\.items).count == 1)
    }
}

@Suite("Index")
struct IndexTests {
    @Test func reindexFromScratchIsDeterministic() async throws {
        let m = try tempVault()
        try await seed(m)
        let d1 = m.index.digest()
        let today1 = Today.build(m, now: at("2026-12-07T10:48")).plainText
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: m.vault.indexURL.path + suffix) }
        let m2 = try Moss(root: m.vault.root)
        try m2.index.reindex()
        #expect(m2.index.digest() == d1)
        #expect(Today.build(m2, now: at("2026-12-07T10:48")).plainText == today1)
    }

    @Test func searchFindsWordsAndPrefixes() async throws {
        let m = try tempVault()
        _ = try await m.run("note.create", ["title": "Ingestion v2", "body": "Cache invalidation downstream of ingestion fails quietly."], you)
        #expect(m.index.search("invalid").first?.note.title == "Ingestion v2")
        #expect(m.index.search("quiet ingest").count == 1)
    }

    @Test func outsideEditsAreSeenOnUpdate() async throws {
        let m = try tempVault()
        try m.vault.write("notes/outside.md", "# Outside\n\n[] email @marcus\n")
        try m.index.update(path: "notes/outside.md")
        #expect(m.index.note(path: "notes/outside.md")?.title == "Outside")
        #expect(m.index.promises().count == 1)
    }
}

@Suite("Today")
struct TodayTests {
    @Test func meetingsMoveFromNextToNowToDone() async throws {
        let m = try tempVault()
        try await seed(m)
        let t = Today.build(m, now: at("2026-12-07T10:48"))
        #expect(t.meetings.map(\.state) == [.done, .next, .later, .later])
        #expect(t.meetings[1].status == "in 12 min")
        #expect(t.nextMeetingLabel == "next in 12 min")
        let later = Today.build(m, now: at("2026-12-07T11:10"))
        #expect(later.meetings[1].state == .now)
        #expect(t.jots.count == 3)
        #expect(!t.promises.flatMap(\.items).isEmpty)
    }

    @Test func prepShowsWhatYouLastNotedWithThem() async throws {
        let m = try tempVault()
        try await seed(m)
        let t = Today.build(m, now: at("2026-12-07T10:48"))
        let marcus = try #require(t.meetings.first { $0.meeting.title.contains("Marcus") })
        #expect(marcus.lastNote != nil)
        #expect(marcus.memory?.contains("deploy pipeline") == true)
    }

    @Test func resurfacesAnOldRelevantNoteWithoutAI() async throws {
        let m = try tempVault()
        try await seed(m)
        let t = Today.build(m, now: at("2026-12-07T10:48"))
        let r = try #require(t.resurfaced)
        #expect(r.quote.contains("idempotency"))
        #expect(r.label == "from march")
    }
}

/// A small version of the mockup's day.
func seed(_ m: Moss) async throws {
    func run(_ c: String, _ a: JSON, _ when: String, _ actor: Actor = .you) async throws {
        _ = try await m.run(c, a, CommandContext(actor: actor, now: at(when)))
    }
    try await run("person.create", ["name": "Priya Shah", "aliases": ["Priya S."]], "2026-03-01T09:00")
    try await run("person.create", ["name": "Marcus Lee"], "2026-03-01T09:00")
    try await run("person.create", ["name": "Dana Okafor"], "2026-03-01T09:00")
    try await run("topic.create", ["name": "Ingestion v2", "aliases": ["ingestion"]], "2026-03-01T09:00")
    try await run("note.create", ["title": "Retry logic", "body": "# Retry logic\n\nWe should stop building bespoke retry logic per service. One idempotency layer, owned by platform. #ingestion\n"], "2026-03-12T16:00")
    try await run("jot.create", ["text": "@marcus frustrated with the deploy pipeline, curious about infra"], "2026-11-16T15:40")
    try await run("meeting.upsert", ["title": "1:1 · Priya Shah", "start": "2026-12-07T09:30", "end": "2026-12-07T10:00", "attendees": ["Priya Shah"]], "2026-12-07T07:00")
    try await run("meeting.upsert", ["title": "Architecture review · Ingestion v2", "start": "2026-12-07T11:00", "end": "2026-12-07T12:00", "attendees": ["Dana Okafor", "Priya Shah"]], "2026-12-07T07:00")
    try await run("meeting.upsert", ["title": "Platform staff sync", "start": "2026-12-07T13:00", "end": "2026-12-07T13:45"], "2026-12-07T07:00")
    try await run("meeting.upsert", ["title": "1:1 · Marcus Lee", "start": "2026-12-07T15:30", "end": "2026-12-07T16:00", "attendees": ["Marcus Lee"]], "2026-12-07T07:00")
    try await run("jot.create", ["text": "cache invalidation in #ingestion is the actual problem, not throughput"], "2026-12-07T08:12")
    try await run("jot.create", ["text": "[] get back to @sam on the staff hiring loop"], "2026-12-07T08:40")
    try await run("jot.create", ["text": "@priya promo: lead with the migration, not the on-call fixes"], "2026-12-07T08:55")
    try await run("note.create", ["title": "Ingestion v2: design doc", "body": "# Ingestion v2\n\n## Problem\n\nEvery team writes its own retry logic.\n\n- [ ] Review Dana's rate-limiting RFC today\n"], "2026-12-04T17:00")
}
