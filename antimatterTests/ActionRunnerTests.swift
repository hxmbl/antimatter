import Foundation
import Testing
@testable import antimatter

@MainActor
@Suite(.serialized)
struct ActionRunnerTests {

    /// `ActionRunner.run` turns a command line into an outcome.
    @Test func sumAppendsResultAndReportsValue() {
        _ = NoteStore.shared.create(text: "5\n3\n10\n")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run(".sum")
        #expect(outcome.ok == true)
        #expect(outcome.message == ".sum = 18")
        #expect(NoteStore.shared.activeNote.text.hasSuffix(".sum = 18"))
    }

    @Test func calculationAppendsAndReturnsResult() {
        _ = NoteStore.shared.create(text: "")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run("384 * 27")
        #expect(outcome.ok == true)
        #expect(outcome.message == "10368")
        #expect(NoteStore.shared.activeNote.text.hasSuffix("384 * 27 = 10368"))
    }

    @Test func emptyAggregateIsAFailure() {
        _ = NoteStore.shared.create(text: "no numbers here")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run(".sum")
        #expect(outcome.ok == false)
        #expect(outcome.message == "No numbers in the note to sum")
        #expect(NoteStore.shared.activeNote.text == "no numbers here")
    }

    @Test func newNoteReportsItsTitle() {
        defer { resetActiveNote() }
        let outcome = ActionRunner.create(text: "hello")
        #expect(outcome.ok == true)
        #expect(outcome.message == "New note — hello")
    }

    @Test func clearClearsTheActiveNote() {
        _ = NoteStore.shared.create(text: "something to clear")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run(".clear")
        #expect(outcome.ok == true)
        #expect(outcome.message == "Note cleared")
        #expect(NoteStore.shared.activeNote.text == "")
    }

    @Test func deleteDeletesTheActiveNote() {
        let first = NoteStore.shared.create(text: "first note")
        let second = NoteStore.shared.create(text: "second note to delete")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run(".delete")
        #expect(outcome.ok == true)
        #expect(outcome.message == "Note deleted")
        #expect(!NoteStore.shared.notes.contains { $0.id == second.id })
        #expect(NoteStore.shared.trash.contains { $0.id == second.id })
        #expect(NoteStore.shared.activeNoteID == first.id)
    }

    @Test func appendAddsToActiveNote() {
        _ = NoteStore.shared.create(text: "first")
        defer { resetActiveNote() }
        let outcome = ActionRunner.append(text: "second")
        #expect(outcome.ok == true)
        #expect(NoteStore.shared.activeNote.text == "first\nsecond")
    }

    @Test func nonCommandProseIsANoOp() {
        _ = NoteStore.shared.create(text: "some ordinary notes")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run("grocery run and milk")
        #expect(outcome.ok == false)
        #expect(outcome.message == "Nothing to do — type a dot-command like `.timer 5`")
        #expect(NoteStore.shared.activeNote.text == "some ordinary notes")
    }

    @Test func statsReportsUsage() {
        let outcome = ActionRunner.run(".stats")
        #expect(outcome.ok == true)
        #expect(outcome.message.contains("Antimatter"))
        #expect(outcome.message.contains("version"))
        #expect(outcome.message.contains("typed"))
    }

    @Test func versionStatesTheAppVersion() {
        _ = NoteStore.shared.create(text: "")
        defer { resetActiveNote() }
        let outcome = ActionRunner.run(".version")
        #expect(outcome.ok == true)
        #expect(outcome.message == ".version = \(AppVersion.text)")
        #expect(NoteStore.shared.activeNote.text == ".version = \(AppVersion.text)")

        let update = ActionRunner.run(".update")
        #expect(update.ok == false)
        #expect(update.message == "Update skipped — isolated run")
    }

    @Test func quitIsDeferredUnderTest() {
        // Terminating inside a test suite would kill the runner; the isolated
        // check turns `.quit` into a benign failure instead.
        let outcome = ActionRunner.run(".quit")
        #expect(outcome.ok == false)
        #expect(outcome.message.contains("isolated"))
    }

    @Test func naturalDurationReadsNaturally() {
        #expect(ActionRunner.naturalDuration(0) == "0 sec")
        #expect(ActionRunner.naturalDuration(0.1) == "1 sec")
        #expect(ActionRunner.naturalDuration(90) == "1 min 30 sec")
        #expect(ActionRunner.naturalDuration(25 * 60) == "25 min")
        #expect(ActionRunner.naturalDuration(3600) == "1 h")
        #expect(ActionRunner.naturalDuration(3900) == "1 h 5 min")
    }

    /// Drops the test-created notes so the shared singleton doesn't leak state.
    private func resetActiveNote() {
        var note = NoteStore.shared.activeNote
        note.text = ""
        note.modifiedAt = Date()
        NoteStore.shared.activeNote = note
        NoteStore.shared.emptyVoid()
        NoteStore.shared.flush()
    }
}
