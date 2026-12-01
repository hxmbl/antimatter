import Foundation
import Testing
@testable import antimatter

/// Tests for caret line ranges, calculation rewrites, return-key decisions,
/// and deferred-commit staleness guards.
struct CaretLineRangeTests {

    private func range(_ text: String, _ location: Int, _ length: Int = 0) -> NSRange? {
        IntentExecution.caretLineRange(in: text, selection: NSRange(location: location, length: length))
    }

    @Test func wholeLineIsReturned() {
        #expect(range("384 * 27", 5) == NSRange(location: 0, length: 8))
    }

    @Test func trailingNewlineIsExcluded() {
        // "first\nsecond\n" — caret inside "second"
        #expect(range("first\nsecond\n", 9) == NSRange(location: 6, length: 6))
        // "…\n" at end-of-line before the newline lands; "# heading" is nine characters
        #expect(range("# heading\nnext line", 3) == NSRange(location: 0, length: 9))
    }

    @Test func lastLineWithoutNewlineStillResolves() {
        let text = "first\nsecond"
        #expect(range(text, text.count - 1) == NSRange(location: 6, length: 6))
    }

    @Test func eachLineMapsToItsOwnRange() {
        let text = "a\nb\nc"
        #expect(range(text, 0) == NSRange(location: 0, length: 1))
        #expect(range(text, 2) == NSRange(location: 2, length: 1))
        #expect(range(text, 4) == NSRange(location: 4, length: 1))
    }

    @Test func emptyFinalLineYieldsZeroLengthRange() {
        #expect(range("done\n", 5) == NSRange(location: 5, length: 0))
        #expect(range("", 0) == NSRange(location: 0, length: 0))
    }

    @Test func spanningSelectionsAndWildLocationsAreRejected() {
        #expect(range("abc", 0, 3) == nil)
        #expect(range("abc", 99) == nil)
    }
}

struct ReturnKeyActionTests {

    private func action(_ line: String) -> IntentExecution.LineAction {
        IntentExecution.action(forLine: line)
    }

    @Test func timersWinOnTheirLines() {
        #expect(action(".timer 5 laundry") == .startTimer(IntentParser.Timer(duration: 300, label: "laundry", name: nil, fullScreen: false)))
        #expect(action(".timer 90s") == .startTimer(IntentParser.Timer(duration: 90, label: "", name: nil, fullScreen: false)))
        #expect(action(".timer 5 mins") == .startTimer(IntentParser.Timer(duration: 300, label: "", name: nil, fullScreen: false)))
        #expect(action(".timer 2 hours tea") == .startTimer(IntentParser.Timer(duration: 7_200, label: "tea", name: nil, fullScreen: false)))
    }

    @Test func namedTimersParseCorrectly() {
        if case .startTimer(let timer) = action(".timer 5 soup name Dinner") {
            #expect(timer.duration == 300)
            #expect(timer.label == "soup")
            #expect(timer.name == "Dinner")
        } else {
            Issue.record("named timer should start")
        }
    }

    @Test func fullScreenTimersParseCorrectly() {
        if case .startTimer(let timer) = action(".timer 10 work full-screen") {
            #expect(timer.duration == 600)
            #expect(timer.label == "work")
            #expect(timer.fullScreen == true)
        } else {
            Issue.record("full-screen timer should start")
        }
    }

    @Test func pomodoroDispatchesCorrectly() {
        if case .startPomodoro(let work, let rest, let cycles) = action(".pomodoro 25/5/4") {
            #expect(work == 1500)
            #expect(rest == 300)
            #expect(cycles == 4)
        } else {
            Issue.record(".pomodoro should dispatch")
        }
        if case .startPomodoro(let work, let rest, let cycles) = action(".pomodoro 50/10") {
            #expect(work == 3000)
            #expect(rest == 600)
            #expect(cycles == 4)
        } else {
            Issue.record(".pomodoro with default cycles should dispatch")
        }
    }

    @Test func stopwatchesStartOnTheirLines() {
        #expect(action(".stopwatch") == .startStopwatch(""))
        #expect(action(".stopwatch pizza") == .startStopwatch("pizza"))
        #expect(action(".STOPWATCH pasta timer") == .startStopwatch("pasta timer"))
        #expect(action(".stopwatch") != .cancelStopwatches)
    }

    @Test func pureArithmeticRewrites() {
        #expect(action("384 * 27") == .rewriteCalculation)
        #expect(action("(2+3)*4") == .rewriteCalculation)
        #expect(action("   10 / 4  ") == .rewriteCalculation)
    }

    @Test func trailingEqualsDefersInsteadOfActing() {
        // Asking for an answer must never double as starting a timer.
        #expect(action("384 * 27 =") == .nothing)
        #expect(action(".timer 5 =") == .nothing)
        #expect(action("timer 5 =") == .nothing) // a bare word stays inert
        #expect(action("-5 =") == .nothing)
    }

    @Test func ordinaryTextStaysText() {
        for line in ["", "   ", "hello world", "TODO: investigate this",
                     "42", "rent is due"] {
            #expect(action(line) == .nothing, "`\(line)` should do nothing on return")
        }
    }

    @Test func datesAndUnitsBecomeAnswers() {
        let weekday = IntentExecution.action(forLine: "2026-08-22")
        guard case .rewriteLine(let replacement) = weekday else {
            Issue.record("date should rewrite")
            return
        }
        #expect(replacement.contains(" = "))
        if case .rewriteLine = IntentExecution.action(forLine: "days until 2026-09-01") {} else {
            Issue.record("days until should rewrite")
        }
        if case .rewriteLine = IntentExecution.action(forLine: "12 kg → lb") {} else {
            Issue.record("unit conversion should rewrite")
        }
    }

    @Test func bareDefinitionsStayText() {
        #expect(IntentExecution.action(forLine: "price = 4 * 12", in: "price = 4 * 12") == .nothing)
        #expect(IntentExecution.action(forLine: "a = 5", in: "a = 5") == .nothing)
    }

    @Test func dotCommandsNeedTheDot() {
        // Without the dot these are ordinary words; with it they command.
        #expect(action("sum") == .nothing)
        #expect(action("paste") == .nothing)
        #expect(action("help") == .nothing)
        #expect(IntentExecution.action(forLine: ".sum") == .nothing) // no buffer → no aggregate
        if case .insertAggregate(.sum) = IntentExecution.action(forLine: ".sum", in: "12\n34\n.sum") {} else {
            Issue.record(".sum with a buffer should aggregate")
        }
        if case .startPasteStream = IntentExecution.action(forLine: ".paste", in: "") {} else {
            Issue.record(".paste should start streaming")
        }
    }

    @Test func newNoteIsACommand() {
        if case .newNote = IntentExecution.action(forLine: ".new", in: "") {} else {
            Issue.record(".new should create a new note")
        }
        #expect(IntentExecution.preview(forLine: ".new") == "⏎ creates a new, empty note")
        #expect(IntentExecution.helpText.contains(".new"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".new" })
        #expect(IntentExecution.completions(for: ".n")?.contains(".new ") == true)
        // Without the dot it is an ordinary line.
        #expect(IntentExecution.action(forLine: "new", in: "") == .nothing)
    }

    @Test func clearNoteIsACommand() {
        #expect(IntentExecution.action(forLine: ".clear", in: "some text") == .clearNote)
        #expect(IntentExecution.preview(forLine: ".clear") == "⏎ clears the note")
        #expect(IntentExecution.helpText.contains(".clear"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".clear" })
        #expect(IntentExecution.completions(for: ".cl")?.contains(".clear ") == true)
        #expect(IntentExecution.action(forLine: "clear", in: "some text") == .nothing)
    }

    @Test func switchNoteIsACommand() {
        if case .showNoteSwitcher = IntentExecution.action(forLine: ".switch", in: "") {} else {
            Issue.record(".switch should open the note switcher")
        }
        #expect(IntentExecution.preview(forLine: ".switch") == "⏎ switches to another note")
        #expect(IntentExecution.helpText.contains(".switch"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".switch" })
        #expect(IntentExecution.completions(for: ".sw")?.contains(".switch ") == true)
        // Without the dot it is an ordinary line.
        #expect(IntentExecution.action(forLine: "switch", in: "") == .nothing)
    }

    @Test func deleteNoteIsACommand() {
        if case .deleteNote = IntentExecution.action(forLine: ".delete", in: "") {} else {
            Issue.record(".delete should delete the current note")
        }
        #expect(IntentExecution.preview(forLine: ".delete") == "⏎ deletes the note")
        #expect(IntentExecution.helpText.contains(".delete"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".delete" })
        #expect(IntentExecution.completions(for: ".de")?.contains(".delete ") == true)
        // Without the dot it is an ordinary line.
        #expect(IntentExecution.action(forLine: "delete", in: "") == .nothing)
    }

    @Test func replaceAcceptsBothArrows() {
        for line in [".replace foo → bar", ".replace foo -> bar"] {
            if case .replaceAll(let find, let replace) = IntentExecution.action(forLine: line, in: "") {
                #expect(find == "foo")
                #expect(replace == "bar")
            } else {
                Issue.record("\(line) should replace foo with bar")
            }
            #expect(IntentExecution.preview(forLine: line) == "⏎ replace \"foo\" → \"bar\"")
        }
        // No arrow, or empty search pattern, stays a hint.
        if case .hint = IntentExecution.action(forLine: ".replace foo", in: "") {} else {
            Issue.record(".replace without an arrow should hint")
        }
    }

    @Test func viewOpensReadOnlyNoteMode() {
        #expect(IntentExecution.action(forLine: ".view", in: "note body") == .showView)
        #expect(IntentExecution.preview(forLine: ".view") == "⏎ opens a read-only view (press q to return)")
        #expect(IntentExecution.dotCommands.contains { $0.name == ".view" })
        #expect(IntentExecution.helpText.contains(".view"))
        #expect(IntentExecution.action(forLine: "view", in: "note body") == .nothing)
    }

    @Test func helpExpandsIntoTheCommandReference() {
        if case .showHelp = IntentExecution.action(forLine: ".help", in: "") {} else {
            Issue.record(".help should show the reference block")
        }
        #expect(IntentExecution.helpText.contains(".timer"))
        #expect(IntentExecution.helpText.contains(".stopwatch"))
        #expect(IntentExecution.helpText.contains(".pomodoro"))
        #expect(IntentExecution.helpText.contains(".sum"))
        #expect(IntentExecution.helpText.contains(".paste"))
        #expect(IntentExecution.helpText.contains(".help"))
        #expect(IntentExecution.helpText.contains("days until"))
    }

    @Test func exportCommandsResolveToDestinations() {
        if case .export(.appleNotes) = IntentExecution.action(forLine: ".export notes", in: "") {} else {
            Issue.record(".export notes should export to Apple Notes")
        }
        if case .export(.obsidian) = IntentExecution.action(forLine: ".export obsidian", in: "") {} else {
            Issue.record(".export obsidian should export to Obsidian")
        }
        if case .export(.json) = IntentExecution.action(forLine: ".export json", in: "") {} else {
            Issue.record(".export json should export to JSON")
        }
        if case .export(.csv) = IntentExecution.action(forLine: ".export csv", in: "") {} else {
            Issue.record(".export csv should export to CSV")
        }
        if case .export = IntentExecution.action(forLine: ".export null", in: "") {
            Issue.record(".export null should not resolve to a destination")
        }
        #expect(IntentExecution.action(forLine: ".export", in: "") == .hint("Export where? — `.export notes`, `.export obsidian`, `.export json`, or `.export csv`"))
        #expect(IntentExecution.preview(forLine: ".export notes") == "⏎ exports the note to Apple Notes")
        #expect(IntentExecution.preview(forLine: ".export obsidian") == "⏎ exports the note to Obsidian")
        #expect(IntentExecution.preview(forLine: ".export json") == "⏎ exports the note to JSON")
        #expect(IntentExecution.preview(forLine: ".export csv") == "⏎ exports the note to CSV")
        #expect(IntentExecution.helpText.contains(".export notes"))
        #expect(IntentExecution.helpText.contains(".export obsidian"))
        #expect(IntentExecution.helpText.contains(".export json"))
        #expect(IntentExecution.helpText.contains(".export csv"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".export notes" })
        #expect(IntentExecution.dotCommands.contains { $0.name == ".export obsidian" })
    }

    @Test func settingsAndDebugAreCommands() {
        if case .showSettings = IntentExecution.action(forLine: ".settings", in: "") {} else {
            Issue.record(".settings should open the settings window")
        }
        if case .showDebug = IntentExecution.action(forLine: ".debug", in: "") {} else {
            Issue.record(".debug should show the diagnostics reference")
        }
        #expect(IntentExecution.preview(forLine: ".settings") == "⏎ opens the settings window")
        #expect(IntentExecution.preview(forLine: ".debug") == "⏎ shows diagnostics and the event log")
        #expect(IntentExecution.helpText.contains(".settings"))
        #expect(IntentExecution.helpText.contains(".debug"))
        #expect(IntentExecution.completions(for: ".se")?.contains(".settings ") == true)
        #expect(IntentExecution.completions(for: ".deb")?.contains(".debug ") == true)
        // Without the dot they are ordinary prose lines.
        #expect(IntentExecution.action(forLine: "settings", in: "") == .nothing)
        #expect(IntentExecution.action(forLine: "debug", in: "") == .nothing)
    }

    @Test func statsIsACommand() {
        if case .showStats = IntentExecution.action(forLine: ".stats", in: "") {} else {
            Issue.record(".stats should open the usage report")
        }
        #expect(IntentExecution.preview(forLine: ".stats") == "⏎ shows your usage statistics")
        #expect(IntentExecution.helpText.contains(".stats"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".stats" })
        #expect(IntentExecution.completions(for: ".st")?.contains(".stats ") == true)
        // Without the dot it is an ordinary prose line.
        #expect(IntentExecution.action(forLine: "stats", in: "") == .nothing)
    }

    @Test func versionRewritesToTheAppVersion() {
        #expect(IntentExecution.action(forLine: ".version", in: "") == .rewriteLine(".version = \(AppVersion.text)"))
        #expect(IntentExecution.preview(forLine: ".version") == "⏎ .version = \(AppVersion.text)")
        #expect(IntentExecution.helpText.contains(".version"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".version" })
        #expect(IntentExecution.completions(for: ".ver")?.contains(".version ") == true)
        // Without the dot it is an ordinary prose line.
        #expect(IntentExecution.action(forLine: "version", in: "") == .nothing)

        if case .checkForUpdates = IntentExecution.action(forLine: ".update", in: "") {} else {
            Issue.record(".update should check for updates")
        }
        #expect(IntentExecution.preview(forLine: ".update") == "⏎ checks for updates")
        #expect(IntentExecution.helpText.contains(".update"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".update" })
        #expect(IntentExecution.completions(for: ".upd")?.contains(".update ") == true)
        #expect(IntentExecution.action(forLine: "update", in: "") == .nothing)
    }

    @Test func exitAndQuitQuitTheApp() {
        for line in [".exit", ".quit"] {
            #expect(IntentExecution.action(forLine: line, in: "") == .quit)
            #expect(IntentExecution.preview(forLine: line) == "⏎ quits Antimatter")
        }
        #expect(IntentExecution.helpText.contains(".exit"))
        #expect(IntentExecution.helpText.contains(".quit"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".exit" })
        #expect(IntentExecution.dotCommands.contains { $0.name == ".quit" })
        #expect(IntentExecution.completions(for: ".e")?.contains(".exit ") == true)
        #expect(IntentExecution.completions(for: ".q")?.contains(".quit ") == true)
        // Without the dot they are ordinary prose lines.
        #expect(IntentExecution.action(forLine: "exit", in: "") == .nothing)
        #expect(IntentExecution.action(forLine: "quit", in: "") == .nothing)
    }

    @Test func quietFailuresNowSaySomething() {
        // Unknown dot-commands, a duration-less timer, and an empty
        // aggregate each raise a hint instead of dying silently.
        if case .hint(let message) = IntentExecution.action(forLine: ".frobnicate", in: "") {
            #expect(message.contains(".help"))
        } else {
            Issue.record("unknown dot-command should hint")
        }
        if case .hint(let message) = IntentExecution.action(forLine: ".timer", in: "") {
            #expect(message.contains("duration"))
        } else {
            Issue.record(".timer without a duration should hint")
        }
        if case .hint(let message) = IntentExecution.action(forLine: ".sum", in: "no numbers here") {
            #expect(message.contains("No numbers"))
        } else {
            Issue.record("empty aggregate should hint")
        }
        // Real commands are never reflagged as unknown.
        #expect(IntentExecution.action(forLine: ".help", in: "") != .hint("Not a command — try `.help`"))
    }
}

struct LivePreviewTests {
    @Test func arithmeticPreviewsItsAnswer() {
        #expect(IntentExecution.preview(forLine: "384 * 27") == "⏎ 384 * 27 = 10368")
        #expect(IntentExecution.preview(forLine: "10 / 4") == "⏎ 10 / 4 = 2.5")
    }

    @Test func commandsPreviewTheirOutcome() {
        #expect(IntentExecution.preview(forLine: ".help") == "⏎ opens the reference (press q to close)")
        #expect(IntentExecution.preview(forLine: ".paste") == "⏎ begins paste stream")
        if case .startTimer = IntentExecution.action(forLine: ".timer 90s") {
            #expect(IntentExecution.preview(forLine: ".timer 90s") == "⏎ starts a timer")
        } else {
            Issue.record(".timer should preview")
        }
    }

    @Test func aggregatesPreviewOnlyWithNumbers() {
        #expect(IntentExecution.preview(forLine: ".sum", in: "12\n34\n.sum") == "⏎ .sum = 46 · 2 numbers")
        #expect(IntentExecution.preview(forLine: ".sum", in: "just words") == nil)
    }

    @Test func proseHasNoPreview() {
        for line in ["", "hello world", "TODO: investigate this", "42", "2026-08-22 ="] {
            #expect(IntentExecution.preview(forLine: line) == nil, "`\(line)` should have no preview")
        }
    }

    @Test func answerExtractsThePayload() {
        #expect(IntentExecution.answer(fromLine: "384 * 27 = 10368") == "10368")
        #expect(IntentExecution.answer(fromLine: ".sum = 46") == "46")
        #expect(IntentExecution.answer(fromLine: "days until 2026-09-01 = 8") == "8")
        #expect(IntentExecution.answer(fromLine: "2026-08-22 = Saturday") == "Saturday")
        #expect(IntentExecution.answer(fromLine: "hello world") == nil)
        #expect(IntentExecution.answer(fromLine: "12 kg -> lb") == nil) // not committed yet
        #expect(IntentExecution.answer(fromLine: "price = 4 * 12 = 48") == "48")
    }
}

struct CancelCommandTests {

    @Test func timerCancelDispatches() {
        #expect(IntentExecution.action(forLine: ".timer cancel") == .cancelAllTimers)
        #expect(IntentExecution.action(forLine: ".timer cancel all") == .cancelAllTimers)
        #expect(IntentExecution.preview(forLine: ".timer cancel") == "⏎ cancels all running timers")
    }

    @Test func stopwatchCancelDispatches() {
        #expect(IntentExecution.action(forLine: ".stopwatch cancel") == .cancelStopwatches)
        #expect(IntentExecution.action(forLine: ".stopwatch cancel all") == .cancelStopwatches)
        #expect(IntentExecution.preview(forLine: ".stopwatch cancel") == "⏎ cancels all stopwatches")
        #expect(IntentExecution.preview(forLine: ".stopwatch soup") == "⏎ starts a stopwatch")
        // ".stopwatch cancel xyz" is not a cancel and not a useful label.
        if case .hint(let message) = IntentExecution.action(forLine: ".stopwatch cancel xyz") {
            #expect(message.contains("cancel"))
        } else {
            Issue.record(".stopwatch cancel with arguments should hint")
        }
    }

    @Test func reminderCancelDispatches() {
        #expect(IntentExecution.action(forLine: ".reminder cancel") == .cancelAllReminders)
        #expect(IntentExecution.action(forLine: ".reminder cancel all") == .cancelAllReminders)
        #expect(IntentExecution.preview(forLine: ".reminder cancel") == "⏎ cancels all reminders")
    }

    @Test func cancelNeverCollidesWithARealCommand() {
        #expect(IntentExecution.action(forLine: ".timer 5") != .cancelAllTimers)
        #expect(IntentExecution.action(forLine: ".remind in 10 mins call mom") != .cancelAllReminders)
    }
}

struct CommandCompletionTests {

    private func completions(_ prefix: String) -> [String]? {
        IntentExecution.completions(for: prefix)
    }

    @Test func partialDotCommandsMatch() {
        #expect(completions(".ti") == [".timer <duration> ", ".time "])
        #expect(completions(".sto") == [".stopwatch "])
        #expect(completions(".pom") == [".pomodoro 25/5/4 "])
        #expect(completions(".su")?.contains(".sum ") == true)
        #expect(completions(".sw")?.contains(".switch ") == true)
        #expect(completions(".h")?.contains(".help ") == true)
    }

    @Test func fuzzyAndDescriptionMatchesFindCommands() {
        let fuzzyNames = IntentExecution.completionCandidates(for: ".rmnd").map(\.name)
        #expect(fuzzyNames.contains(".remind"))

        let descriptionMatches = IntentExecution.completionCandidates(for: ".countdown").map(\.name)
        #expect(descriptionMatches.contains(".timer"))
    }

    @Test func commandVocabularyIncludesConcreteArgumentHints() {
        let timer = IntentExecution.dotCommands.first { $0.name == ".timer" }
        #expect(timer?.snippet == ".timer <duration> ")
        #expect(timer?.description.contains("<duration>") == true)

        let cancelTimer = IntentExecution.dotCommands.first { $0.name == ".timer cancel all" }
        #expect(cancelTimer?.snippet == ".timer cancel all ")

        let cancelReminder = IntentExecution.dotCommands.first { $0.name == ".reminder cancel all" }
        #expect(cancelReminder?.snippet == ".reminder cancel all ")
    }

    @Test func completionCandidatesStayGroupedByCategory() {
        let candidates = IntentExecution.completionCandidates(for: ".")
        let categories = candidates.map(\.category)
        let order = Dictionary(uniqueKeysWithValues:
            IntentExecution.DotCommandCategory.allCases.enumerated().map { ($0.element, $0.offset) })
        let categoryOrder = categories.map { order[$0]! }
        #expect(categoryOrder == categoryOrder.sorted())
    }

    @Test func usageCountRanksWithinACategory() {
        let usage: [String: Int] = [".stats": 9, ".settings": 1]
        let names = IntentExecution.completionCandidates(for: ".s") { usage[$0, default: 0] }
            .filter { $0.category == .searchSystem }
            .map(\.name)
        #expect(names.first == ".stats")
        #expect(names.contains(".settings"))
    }

    @Test func multiWordCommandsStayHiddenUntilTheirParentIsTyped() {
        let timer = IntentExecution.completionCandidates(for: ".ti").map(\.name)
        #expect(timer.contains(".timer"))
        #expect(!timer.contains(".timer cancel all"))
        let timerReady = IntentExecution.completionCandidates(for: ".timer").map(\.name)
        #expect(timerReady.contains(".timer cancel all"))
        let export = IntentExecution.completionCandidates(for: ".ex").map(\.name)
        #expect(export.contains(".export notes"))
        #expect(export.contains(".exit"))
    }

    @Test func nonCommandsAndEmptyPrefixesDoNotMatch() {
        #expect(completions(".") == nil)
        #expect(completions("time") == nil)
        #expect(completions("hello") == nil)
    }
}

struct CalculationCommitTests {

    private func commit(_ text: String, _ location: Int = 0, _ length: Int? = nil) -> IntentExecution.Commit? {
        let nsLength = (text as NSString).length
        let range = NSRange(location: location, length: length ?? nsLength)
        return IntentExecution.calculationCommit(in: text, at: range)
    }

    @Test func answerAppendsWithSpacing() {
        #expect(commit("384 * 27")?.replacement == "384 * 27 = 10368")
        #expect(commit("10 / 4")?.replacement == "10 / 4 = 2.5")
        #expect(commit("2^10")?.replacement == "2^10 = 1024")
    }

    @Test func indentationSurvivesTheRewrite() {
        #expect(commit("  10 / 4")?.replacement == "  10 / 4 = 2.5")
        #expect(commit("\t2^10")?.replacement == "\t2^10 = 1024")
    }

    @Test func typedEqualsFormReplacesTheQuestionMarkToo() {
        let result = commit("384 * 27 =")
        #expect(result?.replacement == "384 * 27 = 10368")
        #expect(result?.range.length == 10)  // includes the `=`
    }

    @Test func rewriteTargetsOnlyItsOwnSegment() throws {
        let buffer = "todo\n384 * 27\ntimer"
        let result = try #require(commit(buffer, 5, 8))
        #expect(result.range == NSRange(location: 5, length: 8))
        let after = (buffer as NSString).replacingCharacters(in: result.range, with: result.replacement)
        #expect(after == "todo\n384 * 27 = 10368\ntimer")
    }

    @Test func datesProseAndIdentitiesStayUntouched() {
        for line in ["2026-08-22", "12-31", "hello world", "42", "-5 =", "1 / 0", "(2+3"] {
            #expect(commit(line) == nil, "`\(line)` should not be rewritten")
        }
    }

    @Test func emptyAndOutOfBoundsRangesDoNothing() {
        #expect(IntentExecution.calculationCommit(in: "384 * 27", at: nil) == nil)
        #expect(IntentExecution.calculationCommit(in: "384 * 27", at: NSRange(location: 0, length: 0)) == nil)
        #expect(IntentExecution.calculationCommit(in: "abc", at: NSRange(location: 1, length: 99)) == nil)
    }

    @Test func composedWithCaretLineRangeItRewritesTheBuffer() throws {
        let before = "notes\n\n384 * 27"
        let lineRange = try #require(IntentExecution.caretLineRange(
            in: before, selection: NSRange(location: before.count, length: 0)))
        let result = try #require(IntentExecution.calculationCommit(in: before, at: lineRange))
        let after = (before as NSString).replacingCharacters(in: result.range, with: result.replacement)
        #expect(after == "notes\n\n384 * 27 = 10368")
    }
}

struct DeferredCommitGuardTests {

    private func stale(view: String, bound: String, focus: Bool) -> Bool {
        IntentExecution.isDeferredCommitStale(viewText: view, boundText: bound, viewHasFocus: focus)
    }

    @Test func freshUnmovedTextCommits() {
        #expect(!stale(view: "384 * 27 =", bound: "384 * 27 =", focus: true))
    }

    @Test func editedElsewhereMeansStale() {
        // The user kept typing while the async commit was in flight.
        #expect(stale(view: "384 * 27 = and more", bound: "384 * 27 =", focus: true))
    }

    @Test func lostFocusMeansStale() {
        #expect(stale(view: "384 * 27 =", bound: "384 * 27 =", focus: false))
    }
}

struct TimeReevaluationTests {

    @Test func containsTimeExpressionsDetectsTimeCommands() {
        #expect(IntentExecution.containsTimeExpressions(".time"))
        #expect(IntentExecution.containsTimeExpressions(".time = 2:30 PM"))
        #expect(IntentExecution.containsTimeExpressions("some text\n.time\nmore text"))
        #expect(IntentExecution.containsTimeExpressions("notes\n.time = 10:00 AM\ntodo"))
    }

    @Test func containsTimeExpressionsIgnoresNonTimeLines() {
        #expect(!IntentExecution.containsTimeExpressions(""))
        #expect(!IntentExecution.containsTimeExpressions("hello world"))
        #expect(!IntentExecution.containsTimeExpressions(".timer 5"))
        #expect(!IntentExecution.containsTimeExpressions(".sum"))
        #expect(!IntentExecution.containsTimeExpressions("time"))
    }

    /// The clock is render-only now: instead of rewriting `.time = <stamp>`
    /// to the current minute, normalization strips the stored stamp to bare
    /// `.time` once, and the ghost keeps the line live.
    @Test func timeNormalizationStripsStoredStamps() {
        let text = ".time = \(TimeIntent.format(Date().addingTimeInterval(-120)))"
        let commits = IntentExecution.timeNormalizationCommits(in: text)
        #expect(commits.count == 1)
        #expect(commits.first?.replacement == ".time")
    }

    @Test func timeNormalizationIgnoresBareTimeLines() {
        #expect(IntentExecution.timeNormalizationCommits(in: ".time").isEmpty,
                "A bare .time is already normalized")
    }

    @Test func timeNormalizationIgnoresNonTimeLines() {
        let text = ".timer 5\n.sum\n384 * 27 = 10368\n:time = 4"
        #expect(IntentExecution.timeNormalizationCommits(in: text).isEmpty,
                "Non-.time lines should not generate normalization commits")
    }

    @Test func timeNormalizationPreservesIndentation() {
        let text = "  .time = \(TimeIntent.format(Date().addingTimeInterval(-120)))"
        let commits = IntentExecution.timeNormalizationCommits(in: text)
        #expect(commits.count == 1)
        #expect(commits.first?.replacement == "  .time")
    }

    @Test func timeNormalizationHandlesMultipleTimeLines() {
        let stamp = TimeIntent.format(Date().addingTimeInterval(-120))
        let text = ".time = \(stamp)\nsome text\n.time = \(stamp)"
        #expect(IntentExecution.timeNormalizationCommits(in: text).count == 2)
    }

    @Test func timeNormalizationHandlesMixedContent() {
        let stamp = TimeIntent.format(Date().addingTimeInterval(-120))
        let text = ".timer 5\n.time = \(stamp)\n384 * 27 = 10368\n.time = \(stamp)"
        let commits = IntentExecution.timeNormalizationCommits(in: text)
        #expect(commits.count == 2)
        for commit in commits {
            #expect(commit.replacement == ".time")
        }
    }

    @Test func normalizedNotesStayUntouchedByTheClock() {
        // The regression this replaces: a committed `.time` rewrote the note
        // every minute. After normalization there is nothing left to commit,
        // whatever the clock says.
        #expect(IntentExecution.timeNormalizationCommits(in: ".time\nnotes").isEmpty)
    }
}

/// `.sum 10 20 30` (and friends) aggregate the numbers typed on the line,
/// falling back to the whole note when no arguments are given. `.time`
/// stamps the wall clock.
struct InlineAggregateAndTimeTests {

    @Test func inlineSumWinsOverTheNote() {
        #expect(IntentExecution.preview(forLine: ".sum 10 20 30", in: "999") == "⏎ .sum 10 20 30 = 60 · 3 numbers")
        let commit = IntentExecution.aggregateCommit(
            .sum, keyword: ".sum 10 20 30",
            in: "999\n.sum 10 20 30",
            at: NSRange(location: 4, length: 13))
        #expect(commit?.replacement == ".sum 10 20 30 = 60")
    }

    @Test func inlineAvgAndCountWorkTheSameWay() {
        #expect(IntentExecution.preview(forLine: ".avg 10 20 30", in: "999") == "⏎ .avg 10 20 30 = 20 · 3 numbers")
        #expect(IntentExecution.preview(forLine: ".count 10 20 30", in: "999") == "⏎ .count 10 20 30 = 3 · 3 numbers")
        #expect(IntentExecution.preview(forLine: ".total 10 20 30", in: "999") == "⏎ .total 10 20 30 = 60 · 3 numbers")
        #expect(IntentExecution.preview(forLine: ".average 10 20 30", in: "999") == "⏎ .average 10 20 30 = 20 · 3 numbers")
    }

    @Test func bareAggregatesStillReadTheWholeNote() {
        #expect(IntentExecution.preview(forLine: ".sum", in: "5\n10\n.sum") == "⏎ .sum = 15 · 2 numbers")
        #expect(IntentExecution.preview(forLine: ".count", in: "5\n10\n.count") == "⏎ .count = 2 · 2 numbers")
    }

    @Test func inlineArgumentsStayTiedToTheCommand() {
        // `sum` without the dot is prose even with numbers after it.
        #expect(IntentExecution.action(forLine: "sum 10 20", in: "sum 10 20") == .nothing)
        // Numbers elsewhere in a note don't leak into explicit arguments.
        #expect(IntentExecution.preview(forLine: ".sum", in: "10\n.sum") == "⏎ .sum = 10 · 1 number")
    }

    @Test func nonNumericArgumentsHint() {
        guard case .hint(let message) = IntentExecution.action(forLine: ".sum hello", in: "10") else {
            Issue.record(".sum hello should hint")
            return
        }
        #expect(message.contains("No numbers"))
    }

    @Test func bareTimeLineIsLeftAlone() {
        // The live clock is a render-only ghost; return just lands a newline.
        #expect(IntentExecution.action(forLine: ".time", in: "") == .nothing)
    }

    @Test func storedStampIsNormalizedOnTouch() {
        #expect(IntentExecution.action(forLine: ".time = 2:31 PM", in: "") == .rewriteLine(".time"))
        #expect(IntentExecution.action(forLine: "  .time = 2:31 PM", in: "") == .rewriteLine("  .time"))
    }

    @Test func timeFormatAndNormalizationSurvive() {
        let fixed = Date(timeIntervalSince1970: 0)
        let stamp = TimeIntent.format(fixed)
        #expect(stamp.range(of: #"^\d{1,2}:\d{2} (AM|PM)$"#, options: .regularExpression) != nil)
        #expect(TimeIntent.normalized("  .time = \(stamp)") == "  .time")
        #expect(TimeIntent.normalized(".time") == nil)
    }

    @Test func timeAppearsInDiscovery() {
        #expect(IntentExecution.helpText.contains(".time"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".time" })
        #expect(IntentExecution.preview(forLine: ".time")?.contains(".time") == true)
    }
}

// MARK: - Inline translation

struct InlineTranslationTests {

    private func request(_ text: String, line: String) -> IntentExecution.TranslationRequest? {
        let range = (text as NSString).range(of: line)
        guard range.location != NSNotFound else { return nil }
        return IntentExecution.translationRequest(in: text, at: range)
    }

    @Test func inlineTokenTranslatesTheTextBeforeIt() {
        let text = "Bonjour tout le monde .translate"
        guard let request = request(text, line: text) else {
            Issue.record(".translate should produce a request")
            return
        }
        #expect(request.range == NSRange(location: 0, length: (text as NSString).length))
        #expect(request.matched == text)
        #expect(request.original == "Bonjour tout le monde")
        #expect(request.source == "Bonjour tout le monde")

        let commit = IntentExecution.translationCommit(for: request, translation: "Hello everyone")
        #expect(commit.range == request.range)
        #expect(commit.replacement == "Bonjour tout le monde\nHello everyone")
    }

    @Test func trailingSpacesAfterTheTokenAreRemoved() {
        let text = "  Bonjour .translate   "
        guard let request = request(text, line: text) else {
            Issue.record(".translate should ignore trailing spaces")
            return
        }
        #expect(request.original == "  Bonjour")
        let commit = IntentExecution.translationCommit(for: request, translation: " Hello ")
        #expect(commit.replacement == "  Bonjour\nHello")
    }

    @Test func theWholeNotePrefixIsTranslated() {
        let text = "First line\n\nDeuxième .translate"
        guard let request = request(text, line: "Deuxième .translate") else {
            Issue.record("multi-line .translate should produce a request")
            return
        }
        #expect(request.original == "First line\n\nDeuxième")
        #expect(request.source == "First line\n\nDeuxième")
        #expect(request.range == NSRange(
            location: 0,
            length: NSMaxRange((text as NSString).range(of: "Deuxième .translate"))))
    }

    @Test func aCommandOnItsOwnLineDoesNotLeaveABlankLine() {
        let text = "Bonjour\n.translate"
        guard let request = request(text, line: ".translate") else {
            Issue.record("a command after a line should still translate")
            return
        }
        #expect(request.original == "Bonjour")
        let commit = IntentExecution.translationCommit(for: request, translation: "Hello")
        #expect(commit.replacement == "Bonjour\nHello")
    }

    @Test func emptyInputIsRejected() {
        for text in [".translate", "   .translate", "\n\n.translate"] {
            #expect(request(text, line: ".translate") == nil, "`\(text)` has no text to translate")
        }
    }

    @Test func theTokenMustEndItsLine() {
        #expect(request("Bonjour .translate monde", line: "Bonjour .translate monde") == nil)
        #expect(request("Bonjour .translate.", line: "Bonjour .translate.") == nil)
    }

    @Test func matchingIsCaseInsensitive() {
        guard let request = request("Bonjour .TRANSLATE", line: "Bonjour .TRANSLATE") else {
            Issue.record("uppercase .TRANSLATE should work")
            return
        }
        #expect(request.original == "Bonjour")
    }

    @Test func carriageReturnAfterTheTokenIsIgnored() {
        // `caretLineRange` strips `\n` but leaves the `\r` of a CRLF note.
        let text = "Bonjour .translate\r"
        guard let request = request(text, line: text) else {
            Issue.record("a trailing carriage return should not hide the token")
            return
        }
        #expect(request.original == "Bonjour")
    }

    @Test func returnKeyAndPreviewRecogniseTheToken() {
        #expect(IntentExecution.action(forLine: "Bonjour .translate") == .translate)
        #expect(IntentExecution.action(forLine: "Bonjour .TRANSLATE") == .translate)
        #expect(IntentExecution.action(forLine: "Bonjour .translate monde") == .nothing)
        #expect(IntentExecution.preview(forLine: "Bonjour .translate")?.contains("translates") == true)
        #expect(IntentExecution.helpText.contains(".translate"))
        #expect(IntentExecution.dotCommands.contains { $0.name == ".translate" })
    }
}

/// Tests for the single command registry: dispatch and preview read from the
/// same declaration as completion, help and the deep-link allowlist, and
/// command heads match whole words only.
struct CommandRegistryTests {

    // MARK: Word-boundary heads (the .timerx bug)

    @Test func timerLookalikeGetsTheUnknownCommandHint() {
        // `.timerx` used to enter the timer family's `hasPrefix(".timer")`
        // gate and answer with the timer usage hint.
        #expect(IntentExecution.action(forLine: ".timerx", in: "") == .hint("Not a command — try `.help`"))
    }

    @Test func stopwatchLookalikeGetsTheUnknownCommandHint() {
        #expect(IntentExecution.action(forLine: ".stopwatchx", in: "") == .hint("Not a command — try `.help`"))
    }

    @Test func reminderLookalikeGetsTheUnknownCommandHint() {
        // The gate was `hasPrefix(".remind")`, so `.remindxyz` got the
        // reminder usage hint — and `.remindme in 10 mins stretch` could
        // even start a reminder.
        #expect(IntentExecution.action(forLine: ".remindxyz", in: "") == .hint("Not a command — try `.help`"))
        if case .startReminder = IntentExecution.action(forLine: ".remindme in 10 mins stretch", in: "") {
            Issue.record("a .remind lookalike must never start a reminder")
        }
    }

    @Test func lookalikesPreviewNothing() {
        #expect(IntentExecution.preview(forLine: ".timerx") == nil)
        #expect(IntentExecution.preview(forLine: ".stopwatchx") == nil)
    }

    // MARK: Real commands still dispatch and preview

    @Test func timerFamilyStillDispatches() {
        if case .startTimer = IntentExecution.action(forLine: ".timer 5", in: "") {} else {
            Issue.record(".timer 5 should start a timer")
        }
        #expect(IntentExecution.action(forLine: ".timer cancel all", in: "") == .cancelAllTimers)
        #expect(IntentExecution.action(forLine: ".timer list", in: "") == .listTimers)
        #expect(IntentExecution.preview(forLine: ".timer 5") == "⏎ starts a timer")
        #expect(IntentExecution.preview(forLine: ".timer list") == "⏎ lists running timers")
        #expect(IntentExecution.preview(forLine: ".timer cancel all") == "⏎ cancels all running timers")
    }

    @Test func stopwatchAndReminderFamiliesStillDispatch() {
        #expect(IntentExecution.action(forLine: ".stopwatch", in: "") == .startStopwatch(""))
        #expect(IntentExecution.action(forLine: ".stopwatch cancel all", in: "") == .cancelStopwatches)
        #expect(IntentExecution.action(forLine: ".stopwatch list", in: "") == .listStopwatches)
        #expect(IntentExecution.action(forLine: ".reminder cancel all", in: "") == .cancelAllReminders)
        #expect(IntentExecution.action(forLine: ".remind list", in: "") == .listReminders)
        #expect(IntentExecution.preview(forLine: ".stopwatch") == "⏎ starts a stopwatch")
        #expect(IntentExecution.preview(forLine: ".reminder list") == "⏎ lists upcoming reminders")
    }

    @Test func singleWordCommandsStillDispatch() {
        #expect(IntentExecution.action(forLine: ".new", in: "") == .newNote)
        #expect(IntentExecution.action(forLine: ".clear", in: "") == .clearNote)
        #expect(IntentExecution.action(forLine: ".switch", in: "") == .showNoteSwitcher)
        #expect(IntentExecution.action(forLine: ".delete", in: "") == .deleteNote)
        #expect(IntentExecution.action(forLine: ".help", in: "") == .showHelp)
        #expect(IntentExecution.action(forLine: ".view", in: "") == .showView)
        #expect(IntentExecution.action(forLine: ".settings", in: "") == .showSettings)
        #expect(IntentExecution.action(forLine: ".debug", in: "") == .showDebug)
        #expect(IntentExecution.action(forLine: ".stats", in: "") == .showStats)
        #expect(IntentExecution.action(forLine: ".vars", in: "") == .showVariables)
        #expect(IntentExecution.action(forLine: ".exit", in: "") == .quit)
        #expect(IntentExecution.action(forLine: ".quit", in: "") == .quit)
        #expect(IntentExecution.action(forLine: ".find", in: "") == .showFindPanel)
        #expect(IntentExecution.action(forLine: ".paste", in: "") == .startPasteStream)
    }

    @Test func exportAndReplaceStillDispatch() {
        #expect(IntentExecution.action(forLine: ".export obsidian", in: "") == .export(.obsidian))
        #expect(IntentExecution.action(forLine: ".export", in: "") == .hint("Export where? — `.export notes`, `.export obsidian`, `.export json`, or `.export csv`"))
        #expect(IntentExecution.action(forLine: ".replace foo → bar", in: "") == .replaceAll(find: "foo", replacement: "bar"))
        #expect(IntentExecution.action(forLine: ".replace", in: "") == .hint("Not a command — try `.help`"))
        #expect(IntentExecution.preview(forLine: ".export json") == "⏎ exports the note to JSON")
    }

    // MARK: One registry drives every surface

    @Test func completionVocabularyIsDerivedFromTheRegistry() {
        #expect(IntentExecution.dotCommands.count == 39)
        #expect(IntentExecution.dotCommands == IntentExecution.commandSpecs.flatMap(\.completions))
    }

    @Test func everySingleWordCommandDispatches() {
        // A command completion teaches must never land on the generic
        // unknown-command hint. Multi-word entries need their arguments;
        // bare `.replace` intentionally stays unknown (see
        // exportAndReplaceStillDispatch), as before.
        let unknown: IntentExecution.LineAction = .hint("Not a command — try `.help`")
        let intentionallyUnknown: Set<String> = [".replace"]
        for command in IntentExecution.dotCommands
            where !command.name.contains(" ") && !intentionallyUnknown.contains(command.name) {
            #expect(IntentExecution.action(forLine: command.name, in: "") != unknown,
                    "\(command.name) should dispatch")
        }
    }

    @Test func helpTextCoversEveryCommand() {
        for command in IntentExecution.dotCommands {
            #expect(IntentExecution.helpText.contains(command.name),
                    "\(command.name) should appear in .help")
        }
    }

    // MARK: Deep-link allowlist is derived, and unchanged

    @Test func deepLinkHeadsMatchTheLegacyAllowlist() {
        #expect(IntentExecution.deepLinkSafeHeads == [
            ".timer", ".pomodoro", ".stopwatch", ".stopwatch cancel",
            ".remind", ".reminder cancel", ".cancel",
            ".new", ".help", ".stats", ".time", ".date",
            ".sum", ".avg", ".count", ".math", ".currency",
            ".debug", ".settings", ".find", ".replace", ".switch",
        ])
    }

    @Test func deepLinkSafetyStillHolds() {
        #expect(DeepLinkRouter.isSafeCommand(".timer 25 soup"))
        #expect(DeepLinkRouter.isSafeCommand(".stopwatch cancel all"))
        #expect(!DeepLinkRouter.isSafeCommand(".exit"))
        #expect(!DeepLinkRouter.isSafeCommand(".quit"))
        #expect(!DeepLinkRouter.isSafeCommand(".clear"))
        #expect(!DeepLinkRouter.isSafeCommand(".delete"))
        #expect(!DeepLinkRouter.isSafeCommand(".export json"))
        #expect(!DeepLinkRouter.isSafeCommand(".update"))
        // Aliases were never allowlisted; that is unchanged.
        #expect(!DeepLinkRouter.isSafeCommand(".total"))
        #expect(!DeepLinkRouter.isSafeCommand(".average"))
        // Whole-word matching keeps lookalikes out.
        #expect(!DeepLinkRouter.isSafeCommand(".timerx"))
    }
}
