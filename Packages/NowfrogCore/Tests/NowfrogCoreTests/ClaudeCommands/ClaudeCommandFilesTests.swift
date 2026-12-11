import Foundation
import XCTest
@testable import NowfrogCore

/// Notes and Voice Memos commands.
final class ClaudeCommandFilesTests: XCTestCase {
    private func note(_ env: CommandEnv, _ markdown: String, folder: String? = nil) async throws -> Note {
        try await env.notes.create(NoteMarkdown.parse(markdown), folder: folder)
    }

    // MARK: Notes

    func testNotesUpdateReplacesTitleAndBodyFoundByIdOrPath() async throws {
        let env = try makeCommandEnv(self)
        let n = try await note(env, "# Shopping\n- [ ] milk\n")
        await env.applied(command("notes.update", #"{"noteId":"\#(n.id)","path":"Shopping.md","text":"- [ ] eggs\n- [x] bread"}"#))
        var doc = await env.notes.document(n.id)
        XCTAssertEqual(doc?.title, "Shopping")
        XCTAssertEqual(doc, NoteMarkdown.parse("# Shopping\n- [ ] eggs\n- [x] bread\n"))

        await env.applied(command("notes.update", #"{"path":"Shopping.md","title":"Groceries"}"#))
        doc = await env.notes.document(n.id)
        XCTAssertEqual(doc, NoteMarkdown.parse("# Groceries\n- [ ] eggs\n- [x] bread\n"), "no text: the body stays")
        let renamed = await env.notes.note(n.id)
        XCTAssertEqual(renamed?.fileBase, "Groceries")

        // A stale id falls back to the path.
        await env.applied(command("notes.update", ###"{"noteId":"\###(UUID())","path":"Groceries.md","title":"Food","text":"## Today\nmilk"}"###))
        doc = await env.notes.document(n.id)
        XCTAssertEqual(doc?.title, "Food")
        XCTAssertEqual(doc?.blocks.count, 3)
        XCTAssertEqual(doc?.blocks.first?.kind, .title)

        let missing = await env.apply(command("notes.update", #"{"path":"Nope.md","text":"x"}"#))
        XCTAssertEqual(missing.status, .failed)
        XCTAssertTrue(missing.message?.contains("not found") ?? false)
    }

    func testLockedNotesAreNeverTouched() async throws {
        let env = try makeCommandEnv(self)
        let folder = try await env.notes.createFolder("Private")
        let n = try await note(env, "# Secret\nhidden\n", folder: folder)
        try await env.notes.setLocked(n.id, true)
        let file = try unwrapped(await env.notes.fileURL(n.id))
        let before = try Data(contentsOf: file)
        let cmds = [
            command("notes.update", #"{"noteId":"\#(n.id)","path":"Private/Secret.md","text":"leaked"}"#),
            command("notes.move", #"{"noteId":"\#(n.id)","path":"Private/Secret.md"}"#),
            command("notes.pin", #"{"noteId":"\#(n.id)","path":"Private/Secret.md","pinned":true}"#),
            command("notes.delete", #"{"noteId":"\#(n.id)","path":"Private/Secret.md"}"#),
            command("notes.update", #"{"path":"Private/Secret.md","title":"x"}"#),
            command("notes.folder_rename", #"{"name":"Private","newName":"Open"}"#),
            command("notes.folder_delete", #"{"name":"Private"}"#),
        ]
        let report = await env.applier.apply(cmds)
        XCTAssertEqual(report.results.map(\.status), Array(repeating: .failed, count: cmds.count))
        XCTAssertTrue(report.results[0].message?.contains("locked") ?? false, report.results[0].message ?? "")
        XCTAssertEqual(try Data(contentsOf: file), before)
        let after = await env.notes.note(n.id)
        XCTAssertEqual(after?.folder, "Private")
        XCTAssertEqual(after?.pinned, false)
        XCTAssertNil(after?.deletedAt)
    }

    func testNotesMovePinDeleteAndFolders() async throws {
        let env = try makeCommandEnv(self)
        let n = try await note(env, "# Plan\nx\n")
        await env.applied(command("notes.move", #"{"noteId":"\#(n.id)","path":"Plan.md","folder":"Work"}"#))
        var cur = await env.notes.note(n.id)
        XCTAssertEqual(cur?.folder, "Work", "a missing folder is made")
        await env.applied(command("notes.move", #"{"path":"Work/Plan.md","folder":"work"}"#))
        cur = await env.notes.note(n.id)
        XCTAssertEqual(cur?.folder, "Work", "folder names match in any case")
        await env.applied(command("notes.move", #"{"path":"Work/Plan.md"}"#))
        cur = await env.notes.note(n.id)
        XCTAssertNil(cur?.folder, "no folder: top level")

        await env.applied(command("notes.pin", #"{"path":"Plan.md","pinned":true}"#))
        cur = await env.notes.note(n.id)
        XCTAssertEqual(cur?.pinned, true)

        await env.applied(command("notes.folder_create", #"{"name":"Ideas"}"#))
        var folders = await env.notes.folders()
        XCTAssertEqual(folders, ["Ideas", "Work"])
        await env.applied(command("notes.folder_rename", #"{"name":"ideas","newName":"Thoughts"}"#))
        folders = await env.notes.folders()
        XCTAssertEqual(folders, ["Thoughts", "Work"])
        await env.applied(command("notes.move", #"{"path":"Plan.md","folder":"Thoughts"}"#))
        await env.applied(command("notes.folder_delete", #"{"name":"Thoughts"}"#))
        cur = await env.notes.note(n.id)
        XCTAssertNotNil(cur?.deletedAt, "its notes go to Recently Deleted")
        folders = await env.notes.folders()
        XCTAssertEqual(folders, ["Work"])

        let other = try await note(env, "# Old\n")
        await env.applied(command("notes.delete", #"{"noteId":"\#(other.id)","path":"Old.md"}"#))
        let deleted = await env.notes.snapshot().deleted.map(\.id)
        XCTAssertTrue(deleted.contains(other.id))
        let missingFolder = await env.apply(command("notes.folder_delete", #"{"name":"Nope"}"#))
        XCTAssertEqual(missingFolder.status, .failed)
    }

    func testTheNotesInboxStillWorks() async throws {
        let env = try makeCommandEnv(self)
        let done = await env.notes.applyInbox([NotesInboxOp(id: "op1", op: "create", title: "From Claude", text: "hi", folder: nil, noteId: nil)])
        XCTAssertEqual(done, ["op1"])
        let titles = await env.notes.snapshot().notes.map(\.title)
        XCTAssertEqual(titles, ["From Claude"])
    }

    // MARK: Voice Memos

    private func memo(_ env: CommandEnv, title: String) async throws -> VoiceMemo {
        let url = try await env.voiceMemos.newRecordingURL()
        try Data("audio".utf8).write(to: url)
        return try await env.voiceMemos.addRecording(from: url, recordedAt: at(2026, 12, 9, 9), duration: 30, levels: [0.5],
                                                      folder: nil, title: title)
    }

    func testVoiceMemoCommands() async throws {
        let env = try makeCommandEnv(self)
        let m = try await memo(env, title: "Idea")
        await env.applied(command("voiceMemos.rename", #"{"memoId":"\#(m.id)","title":"Song idea"}"#))
        var cur = await env.voiceMemos.memo(m.id)
        XCTAssertEqual(cur?.title, "Song idea")
        await env.applied(command("voiceMemos.favorite", #"{"memoId":"\#(m.id)","favorite":true}"#))
        cur = await env.voiceMemos.memo(m.id)
        XCTAssertEqual(cur?.favorite, true)
        await env.applied(command("voiceMemos.move", #"{"memoId":"\#(m.id)","folder":"Music"}"#))
        cur = await env.voiceMemos.memo(m.id)
        XCTAssertEqual(cur?.folder, "Music")
        await env.applied(command("voiceMemos.move", #"{"memoId":"\#(m.id)"}"#))
        cur = await env.voiceMemos.memo(m.id)
        XCTAssertNil(cur?.folder)

        await env.applied(command("voiceMemos.folder_create", #"{"name":"Lectures"}"#))
        await env.applied(command("voiceMemos.folder_rename", #"{"name":"Lectures","newName":"Talks"}"#))
        var folders = await env.voiceMemos.folders()
        XCTAssertEqual(folders, ["Music", "Talks"])
        await env.applied(command("voiceMemos.folder_delete", #"{"name":"talks"}"#))
        folders = await env.voiceMemos.folders()
        XCTAssertEqual(folders, ["Music"])

        await env.applied(command("voiceMemos.delete", #"{"memoId":"\#(m.id)"}"#))
        let deleted = await env.voiceMemos.recentlyDeleted().map(\.id)
        XCTAssertEqual(deleted, [m.id])
        let gone = await env.apply(command("voiceMemos.rename", #"{"memoId":"\#(m.id)","title":"x"}"#))
        XCTAssertEqual(gone.status, .failed)
    }
}
