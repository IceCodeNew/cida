import AppKit
import ApplicationServices
import XCTest
import os

@testable import Cida

/// The global shortcut's selection import (`Design/spec/panel.md` §一 带入选区).
@MainActor
final class SelectionImportTests: XCTestCase {
  func testSelectionIsTrimmedAndBlankSelectionsAreNoSelection() {
    XCTAssertEqual(SelectedText.normalized("  storage engine\n"), "storage engine")
    XCTAssertEqual(SelectedText.normalized("第一段\n\n第二段"), "第一段\n\n第二段")
    XCTAssertNil(SelectedText.normalized(" \n\t "))
    XCTAssertNil(SelectedText.normalized(""))
    XCTAssertNil(SelectedText.normalized(nil))
  }

  func testNewSelectionReplacesTheSourceAndIsTranslatedAtOnce() async throws {
    let service = RecordingStreamingService()
    let model = AppModel(mode: .improve, inputText: "Previous source", service: service)
    model.stageInputDocument("A staged large document")
    let replacementRevision = model.inputReplacementRevision

    XCTAssertTrue(model.importSelection("The storage engine is new."))

    XCTAssertEqual(model.inputText, "The storage engine is new.")
    XCTAssertEqual(model.currentInputDocument, "The storage engine is new.")
    XCTAssertEqual(model.inputReplacementRevision, replacementRevision + 1)
    XCTAssertEqual(model.mode, .translate)
    let record = try XCTUnwrap(model.result)
    XCTAssertEqual(record.source, "The storage engine is new.")
    XCTAssertEqual(record.phase, .streaming)
    try await waitUntil { record.phase == .completed }
    XCTAssertEqual(
      service.requests,
      [
        ProcessingRequest(
          text: "The storage engine is new.", mode: .translate,
          myLanguage: "简体中文", foreignLanguage: "English")
      ])
  }

  func testTheSameSelectionAgainKeepsTheEditedSourceAndTheResult() async throws {
    let service = RecordingStreamingService()
    let model = AppModel(service: service)
    XCTAssertTrue(model.importSelection("storage engine"))
    let record = try XCTUnwrap(model.result)
    try await waitUntil { record.phase == .completed }
    model.inputText = "storage engine, with more context"
    let replacementRevision = model.inputReplacementRevision

    XCTAssertFalse(model.importSelection("storage engine"))

    XCTAssertEqual(model.inputText, "storage engine, with more context")
    XCTAssertEqual(model.inputReplacementRevision, replacementRevision)
    XCTAssertTrue(model.result === record)
    XCTAssertEqual(service.requests.count, 1, "No second request for the same selection")
  }

  func testServiceRestoresClearedTextEvenWhenSelectionMatchesThePreviousResult() async throws {
    let service = RecordingStreamingService()
    let model = AppModel(service: service, selectionAccess: .fixed(granted: false))
    let board = privatePasteboard()
    board.setString("Cida test.", forType: .string)
    let provider = SelectionService { model.importSelection($0, explicit: true) }
    for _ in 0..<2 {
      model.inputText = ""
      var error: NSString?
      provider.processSelection(board, userData: nil, error: &error)
      XCTAssertNil(error)
      XCTAssertEqual(model.inputText, "Cida test.")
      try await waitUntil { model.result?.phase == .completed }
    }
    XCTAssertEqual(service.requests.map(\.text), ["Cida test.", "Cida test."])
  }

  func testDeclaredServiceDeliversNativeSelectionAndHandlesAdvertisedTypes() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let data = try Data(contentsOf: root.appendingPathComponent("Resources/Cida-Info.plist"))
    let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    let entry = try XCTUnwrap((plist["NSServices"] as? [[String: Any]])?.first)
    XCTAssertEqual(entry["NSPortName"] as? String, plist["CFBundleExecutable"] as? String)
    XCTAssertEqual(entry["NSKeyEquivalent"] as? [String: String], ["default": "E"])
    XCTAssertNil(entry["NSReturnTypes"])
    XCTAssertTrue(SelectionService.instancesRespond(
      to: NSSelectorFromString("\(try XCTUnwrap(entry["NSMessage"] as? String)):userData:error:")))

    let types = try XCTUnwrap(entry["NSSendTypes"] as? [String]).map { NSPasteboard.PasteboardType($0) }
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
    editor.string = "prefix Cida test. suffix"
    let range = (editor.string as NSString).range(of: "Cida test.")
    editor.setSelectedRange(range)
    let sendType = try XCTUnwrap(types.first { editor.validRequestor(forSendType: $0, returnType: nil) != nil })
    let board = privatePasteboard()
    XCTAssertTrue(editor.writeSelection(to: board, types: [sendType]))

    var received: String?
    var error: NSString?
    SelectionService { received = $0; return true }.processSelection(board, userData: nil, error: &error)
    XCTAssertNil(error)
    XCTAssertEqual(received, "Cida test.")
    XCTAssertEqual(editor.selectedRange(), range)

    for type in types {
      board.clearContents()
      board.setString("  选中文字\n ", forType: type)
      let count = board.changeCount
      received = nil
      SelectionService { received = $0; return true }.processSelection(board, userData: nil, error: &error)
      XCTAssertNil(error)
      XCTAssertEqual(received, "选中文字")
      XCTAssertEqual(board.changeCount, count)
    }
  }

  func testServiceRejectsInvalidSensitiveGeneralFileAndBusySubmissions() {
    let board = privatePasteboard()
    let rejecting = SelectionService { _ in XCTFail("Unexpected selection"); return false }
    @MainActor func reject(_ target: NSPasteboard = board, prepare: () -> Void = {}) {
      if target.name != .general { target.clearContents() }
      prepare()
      var error: NSString?
      rejecting.processSelection(target, userData: nil, error: &error)
      XCTAssertNotNil(error)
    }
    reject()
    reject(.general)
    for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.SensitiveType"] {
      reject { board.setString("secret", forType: .string); board.setData(Data(), forType: .init(marker)) }
    }
    reject { board.setString(" \n\t　", forType: .string) }
    reject { board.setData(Data([1, 2]), forType: .png) }
    reject {
      let file = NSPasteboardItem()
      file.setString("file:///tmp/report.txt", forType: .fileURL)
      file.setString("report.txt", forType: .string)
      board.writeObjects([file])
    }

    board.clearContents()
    board.setString("valid", forType: .string)
    var busyError: NSString?
    SelectionService { _ in false }.processSelection(board, userData: nil, error: &busyError)
    XCTAssertEqual(busyError, "辞达正忙，请稍后再试")
  }

  func testNoSelectionForgetsTheLastOneSoItCanBeBroughtInAgain() async throws {
    let service = RecordingStreamingService()
    let model = AppModel(service: service)
    XCTAssertTrue(model.importSelection("storage engine"))
    try await waitUntil { model.result?.phase == .completed }
    model.inputText = "typed by hand"

    XCTAssertFalse(model.importSelection(nil))
    XCTAssertEqual(model.inputText, "typed by hand", "No selection leaves the panel as it is")

    XCTAssertTrue(model.importSelection("storage engine"))
    XCTAssertEqual(model.inputText, "storage engine")
    try await waitUntil { model.result?.phase == .completed }
    XCTAssertEqual(service.requests.map(\.text), ["storage engine", "storage engine"])
  }

  func testANewSelectionSupersedesARunningRequestThatStaysStoppable() async throws {
    let model = AppModel(service: DelayedStreamingService(chunks: ["Slow"], delay: .seconds(5)))
    XCTAssertTrue(model.importSelection("first selection"))
    let first = try XCTUnwrap(model.result)
    try await waitUntil { first.result == "Slow" }

    XCTAssertTrue(model.importSelection("second selection"), "A running request does not block it")
    let second = try XCTUnwrap(model.result)
    XCTAssertFalse(first === second)
    XCTAssertEqual(second.source, "second selection")
    XCTAssertEqual(model.generationState, .waiting(entryID: second.id))
    // The superseded request winds down on its own; it must leave the new
    // one running and stoppable.
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertTrue(model.isProcessing)
    XCTAssertEqual(first.result, "Slow", "The superseded record is no longer written to")

    model.cancelProcessing()
    try await waitUntil { !model.isProcessing }
    XCTAssertEqual(second.phase, .stopped)
  }

  func testDeniedAndMidReadRevocationPreventCopyAndDiscardText() async {
    let targetPID = OSAllocatedUnfairLock<pid_t?>(initialState: nil)
    let copier = RecordingCopier(copied: "fallback")
    let deniedSource = AccessibilitySelectedTextSource(
      targetPID: { targetPID.withLock { $0 } },
      readSelection: { _ in XCTFail("Denied target must not read AX"); return .withheld })
    let denied = await SelectedText.read(from: deniedSource, copyingWith: copier)
    XCTAssertNil(denied)

    targetPID.withLock { $0 = 99999 }
    let switchedSource = AccessibilitySelectedTextSource(
      targetPID: { targetPID.withLock { $0 } },
      readSelection: { _ in
        targetPID.withLock { $0 = 99998 }
        return .nothingSelected(elementText: nil)
      })
    let switched = await SelectedText.read(from: switchedSource, copyingWith: copier)
    XCTAssertNil(switched)
    XCTAssertEqual(copier.copies, 0)

    targetPID.withLock { $0 = 99999 }
    let pasteboard = privatePasteboard()
    let revokedCopier = PasteboardSelectionCopier(
      pasteboardName: pasteboard.name, targetPID: { targetPID.withLock { $0 } }
    ) { _ in
      pasteboard.clearContents()
      pasteboard.setString("private", forType: .string)
      targetPID.withLock { $0 = nil }
      return true
    }
    let copied = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .nothingSelected(elementText: nil)),
      copyingWith: revokedCopier)
    XCTAssertNil(copied)
  }

  func testFallbackModeShowsHiddenBuiltInActionWithoutChangingSettings() {
    var settings = CidaSettings()
    settings.actions.removeAll { $0.id == .improve }
    let model = AppModel(inputText: "draft", settings: settings, service: RecordingStreamingService())
    model.setMode(.improve, animated: false)
    XCTAssertTrue(model.panelActions.contains { $0.id == .improve })
    XCTAssertEqual(model.inputText, "draft")
    XCTAssertEqual(model.settings.actions, settings.actions)
  }

  func testSelectionReadGivesUpAtTheSourceDeadline() async {
    let clock = ContinuousClock()
    let startedAt = clock.now
    let copier = RecordingCopier()
    let selection = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .unreadable(.attributeUnsupported), delay: .seconds(2)), copyingWith: copier)
    XCTAssertNil(selection)
    XCTAssertLessThan(startedAt.duration(to: clock.now), .seconds(1))
    XCTAssertEqual(copier.copies, 0, "An application too slow to answer is not asked to copy")

    let answered = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .selection("selected")), copyingWith: copier)
    XCTAssertEqual(answered, "selected")
  }

  /// §一 复制兜底: whatever the focused element cannot give is copied,
  /// except where Cida must not look.
  func testASelectionTheFocusedElementCannotGiveIsCopied() async {
    let copier = RecordingCopier(copied: "copied")
    let read = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .selection("read")), copyingWith: copier)
    XCTAssertEqual(read, "read")
    XCTAssertEqual(copier.copies, 0)

    let withheld = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .withheld), copyingWith: copier)
    XCTAssertNil(withheld)
    XCTAssertEqual(copier.copies, 0, "A password field or Cida itself is never copied")

    for error in [AXError.apiDisabled, .cannotComplete] {
      let denied = await SelectedText.read(
        from: FixedSelectedTextSource(answer: .unreadable(error)), copyingWith: copier)
      XCTAssertNil(denied)
    }
    XCTAssertEqual(copier.copies, 0)

    let unreadable = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .unreadable(.attributeUnsupported)), copyingWith: copier)
    XCTAssertEqual(unreadable, "copied")
    XCTAssertEqual(copier.copies, 1)

    // Telegram Desktop: the focus stays in the empty message field while
    // text in a message is selected.
    let beside = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .nothingSelected(elementText: "")),
      copyingWith: copier)
    XCTAssertEqual(beside, "copied")
    XCTAssertEqual(copier.copies, 2)
  }

  /// With nothing selected, VS Code copies the line the cursor is on.
  func testACopiedLineOfTheFocusedElementIsNoSelection() async {
    let copier = RecordingCopier(copied: "let engine = Engine()")
    let line = await SelectedText.read(
      from: FixedSelectedTextSource(
        answer: .nothingSelected(elementText: "import Storage\nlet engine = Engine()\n")),
      copyingWith: copier)
    XCTAssertNil(line)
    XCTAssertEqual(copier.copies, 1)

    let unknown = await SelectedText.read(
      from: FixedSelectedTextSource(answer: .nothingSelected(elementText: nil)),
      copyingWith: copier)
    XCTAssertEqual(unknown, "let engine = Engine()", "An element that holds no text rules nothing out")
  }

  func testCopiedSelectionIsTakenAndThePasteboardPutBack() async throws {
    let pasteboard = privatePasteboard()
    let custom = NSPasteboard.PasteboardType("io.xuanwo.cida.test.custom")
    let first = NSPasteboardItem()
    first.setString("what the user copied", forType: .string)
    first.setData(Data([1, 2, 3]), forType: custom)
    let second = NSPasteboardItem()
    second.setString("second item", forType: .string)
    pasteboard.clearContents()
    pasteboard.writeObjects([first, second])

    let copier = PasteboardSelectionCopier(pasteboardName: pasteboard.name, targetPID: { 99999 }) { pid in
      XCTAssertEqual(pid, 99999)
      pasteboard.clearContents()
      pasteboard.setString("  the selection \n", forType: .string)
      return true
    }
    let copied = await copier.copySelection()

    XCTAssertEqual(copied, "the selection")
    let items = try XCTUnwrap(pasteboard.pasteboardItems)
    XCTAssertEqual(items.count, 2)
    XCTAssertEqual(items[0].string(forType: .string), "what the user copied")
    XCTAssertEqual(items[0].data(forType: custom), Data([1, 2, 3]))
    XCTAssertEqual(items[1].string(forType: .string), "second item")
    XCTAssertTrue(
      pasteboard.types?.contains(PasteboardSnapshot.transientType) ?? false,
      "Clipboard managers are told not to record the contents again")
  }

  func testNothingCopiedLeavesThePasteboardUntouched() async {
    let pasteboard = privatePasteboard()
    pasteboard.clearContents()
    pasteboard.setString("what the user copied", forType: .string)
    let changeCount = pasteboard.changeCount

    let copier = PasteboardSelectionCopier(
      copyDeadline: .milliseconds(50), pasteboardName: pasteboard.name, targetPID: { 99999 }
    ) { _ in true }
    let copied = await copier.copySelection()

    XCTAssertNil(copied)
    XCTAssertEqual(pasteboard.changeCount, changeCount)
    XCTAssertEqual(pasteboard.string(forType: .string), "what the user copied")
  }

  func testCopiedFilesAreNoSelectionAndAnEmptyPasteboardStaysEmpty() async {
    let pasteboard = privatePasteboard()
    pasteboard.clearContents()

    let copier = PasteboardSelectionCopier(pasteboardName: pasteboard.name, targetPID: { 99999 }) { _ in
      pasteboard.clearContents()
      pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/report.txt") as NSURL])
      return true
    }
    let copied = await copier.copySelection()

    XCTAssertNil(copied, "Files copied in Finder are not text to translate")
    XCTAssertEqual(pasteboard.pasteboardItems?.count ?? 0, 0)
  }

  func testACopyAfterTheDeadlineIsStillPutBack() async throws {
    let pasteboard = privatePasteboard()
    pasteboard.clearContents()
    pasteboard.setString("what the user copied", forType: .string)

    let copier = PasteboardSelectionCopier(
      copyDeadline: .milliseconds(30), lateCopyWindow: .seconds(1), pasteboardName: pasteboard.name,
      targetPID: { 99999 }
    ) { _ in
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        pasteboard.clearContents()
        pasteboard.setString("late selection", forType: .string)
      }
      return true
    }
    let copied = await copier.copySelection()
    XCTAssertNil(copied, "A copy after the deadline is not waited for")

    try await waitUntil {
      pasteboard.string(forType: .string) == "what the user copied"
    }
  }

  func testNoCommandSentLeavesThePasteboardUntouched() async {
    let pasteboard = privatePasteboard()
    pasteboard.clearContents()
    pasteboard.setString("what the user copied", forType: .string)
    let changeCount = pasteboard.changeCount

    let copier = PasteboardSelectionCopier(pasteboardName: pasteboard.name, targetPID: { 99999 }) { _ in false }
    let copied = await copier.copySelection()

    XCTAssertNil(copied, "Secure input is on")
    XCTAssertEqual(pasteboard.changeCount, changeCount)
  }

  private func privatePasteboard() -> NSPasteboard {
    let pasteboard = NSPasteboard(name: .init("io.xuanwo.cida.tests.\(UUID().uuidString)"))
    addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
    return pasteboard
  }

  private func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @escaping @MainActor () -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
      if clock.now >= deadline {
        XCTFail("Timed out waiting for condition")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

private struct FixedSelectedTextSource: SelectedTextSource {
  let answer: SelectionAnswer
  var delay: Duration = .zero
  var readDeadline: Duration { .milliseconds(100) }

  func currentSelection() async -> SelectionAnswer {
    try? await Task.sleep(for: delay)
    return answer
  }
}

@MainActor
private final class RecordingCopier: SelectionCopier {
  private let copied: String
  private(set) var copies = 0

  init(copied: String = "copied") {
    self.copied = copied
  }

  func copySelection() async -> String? {
    copies += 1
    return copied
  }
}

private final class RecordingStreamingService: TextProcessingService, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedRequests: [ProcessingRequest] = []

  var requests: [ProcessingRequest] {
    lock.withLock { recordedRequests }
  }

  func stream(
    _ request: ProcessingRequest,
    settings: CidaSettings
  ) -> AsyncThrowingStream<String, Error> {
    lock.withLock { recordedRequests.append(request) }
    return AsyncThrowingStream { continuation in
      continuation.yield("Translated")
      continuation.finish()
    }
  }
}
