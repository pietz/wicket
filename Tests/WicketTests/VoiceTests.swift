import AppKit
import Testing

@testable import WicketApp

@MainActor @Test func streamedTextKeepsTheNativeEditorAndCaretInSync() {
  _ = NSApplication.shared
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless], backing: .buffered,
    defer: false)
  let field = NSTextField(string: "")
  field.frame = NSRect(x: 0, y: 0, width: 400, height: 30)
  window.contentView!.addSubview(field)
  #expect(window.makeFirstResponder(field))
  let editor = field.currentEditor() as! NSTextView
  for text in ["Safari", "Safari tomorrow 😀"] {
    SearchField.updateText(text, in: field)
    #expect(editor.string == text && field.stringValue == text)
    #expect(editor.selectedRange() == NSRange(location: text.utf16.count, length: 0))
  }
  editor.insertText(" more", replacementRange: editor.selectedRange())
  #expect(editor.string == "Safari tomorrow 😀 more")
  #expect(!window.isVisible)
  window.orderOut(nil)
}

@MainActor final class FakeTranscriber: Transcriber {
  var feeds: [AsyncThrowingStream<VoiceUpdate, any Error>.Continuation] = []
  var bluetoothAllowed: [Bool] = []
  var stops = 0
  var shutdown: AsyncStream<Never>?
  var captured = VoiceCapture()
  func start(allowBluetooth: Bool, attempt: Int) -> AsyncThrowingStream<VoiceUpdate, any Error> {
    bluetoothAllowed.append(allowBluetooth)
    let (stream, feed) = AsyncThrowingStream.makeStream(of: VoiceUpdate.self)
    feeds.append(feed)
    return stream
  }
  @discardableResult func stop() -> VoiceCapture {
    stops += 1
    feeds.last?.finish()
    return captured
  }
}

@MainActor @Test func bluetoothOnlyAutoStartOffersTheMicButtonForThisSession() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  let fake = FakeTranscriber()
  let input = PanelInput(
    navigator: model.navigator, agent: model.agent, store: model.store,
    transcriber: { fake }, permissionFinished: {})
  input.arm()
  #expect(fake.bluetoothAllowed == [false])
  fake.feeds[0].finish(throwing: VoiceError.bluetoothOnly)
  #expect(await eventually { input.bluetoothHint == VoiceError.bluetoothOnly.description })
  #expect(!input.speaking && input.offersVoice)

  input.stop(.hidden)
  #expect(input.bluetoothHint == nil)
  input.arm()
  fake.feeds[1].finish(throwing: VoiceError.bluetoothOnly)
  #expect(await eventually { input.bluetoothHint != nil })

  input.toggle()
  #expect(fake.bluetoothAllowed == [false, false, true] && input.bluetoothHint == nil)
  fake.feeds[2].yield(.audio(.now))
  #expect(await eventually { input.status == "Listening…" })
  input.stop(.hidden)

  input.arm()
  #expect(fake.bluetoothAllowed == [false, false, true, false])
  await input.finish()
  await model.finish()
}

@MainActor @Test func hiddenRootResultsKeepVoiceStatusInThePillUntilDictationArrives() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  try Data(#"{"resultsOnlyWhenTyping":true}"#.utf8).write(to: model.store.url)
  model.store.load()
  let fake = FakeTranscriber()
  let navigator = model.navigator
  let input = PanelInput(
    navigator: navigator, agent: model.agent, store: model.store,
    transcriber: { fake }, permissionFinished: {})
  #expect(!navigator.presentation.showsCard)
  input.arm()
  #expect(!navigator.presentation.showsCard && navigator.presentation.pillStatus == "Starting voice…")
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { navigator.presentation.pillStatus == "Listening…" })
  #expect(!navigator.presentation.showsCard)
  fake.feeds[0].yield(.transcript("Search"))
  #expect(await eventually { navigator.input == "Search" })
  #expect(navigator.presentation.showsCard && navigator.presentation.pillStatus == nil)
  #expect(navigator.presentation.voiceStatus == "Listening…")
  input.stop(.key)
  #expect(navigator.presentation.showsCard && navigator.presentation.voiceStatus == nil)
  navigator.editInput("")
  #expect(!navigator.presentation.showsCard)
  input.arm()
  fake.feeds[1].finish(throwing: VoiceError.noMicrophone)
  #expect(await eventually { navigator.presentation.pillStatus == VoiceError.noMicrophone.description })
  #expect(!input.speaking && !navigator.presentation.showsCard)
  await input.finish()
  await model.finish()
}

@MainActor @Test func noSpeechWithDigitalSilenceNamesTheInputOnlyInTheUI() async {
  let fake = FakeTranscriber()
  let recorder = RuntimeRecorder()
  let voice = VoiceInput(transcriber: { fake }, runtime: recorder, write: { _ in })
  voice.noSpeechDuration = .milliseconds(15)
  voice.arm()
  fake.captured.silentDevice = "Desk dock"
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .idle })
  #expect(voice.problem == "No sound from Desk dock. Check Sound → Input.")
  #expect(fake.stops == 1)
  #expect(recorder.record.lastVoiceFailure?.errorCase == "silentMicrophone")
  #expect(recorder.record.lastVoiceFailure?.stopReason == "noSpeech")
  #expect(recorder.record.lastVoiceFailure?.osDomain == nil)
}

@MainActor @Test func voiceStreamsRevisionsAndFinalSegmentsWithoutSubmitting() async {
  let fake = FakeTranscriber()
  var input = "existing input"
  let voice = VoiceInput(transcriber: { fake }, write: { input = $0 })
  voice.toggle()
  #expect(voice.state == .starting && fake.feeds.count == 1)
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .listening })
  var transcript = Transcript()
  transcript.apply("Open Cal", isFinal: false)
  fake.feeds[0].yield(.transcript(transcript.text))
  #expect(await eventually { input == "Open Cal" })
  transcript.apply("Open Calendar.", isFinal: true)
  fake.feeds[0].yield(.transcript(transcript.text))
  #expect(await eventually { input == "Open Calendar" })
  transcript.apply("Tomorrow?", isFinal: false)
  fake.feeds[0].yield(.transcript(transcript.text))
  #expect(await eventually { input == "Open Calendar. Tomorrow?" })
  #expect(voice.state == .listening)  // Final segments are not end-of-dictation.
  fake.feeds[0].finish()
  #expect(await eventually { voice.state == .idle })
  #expect(input == "Open Calendar. Tomorrow?" && fake.stops == 1)
}

@MainActor @Test func stopAndRestartRejectOldTranscriptsAndFailures() async {
  let fake = FakeTranscriber()
  var input = ""
  let voice = VoiceInput(transcriber: { fake }, write: { input = $0 })
  voice.toggle()
  voice.toggle()
  #expect(voice.state == .idle && fake.stops == 1)
  voice.toggle()
  if case .terminated = fake.feeds[0].yield(.transcript("stale")) {
  } else {
    Issue.record("Old stream accepted a late transcript")
  }
  fake.feeds[0].finish(throwing: VoiceError.microphoneDenied)
  fake.feeds[1].yield(.audio(.now))
  fake.feeds[1].yield(.transcript("current"))
  #expect(await eventually { input == "current" })
  #expect(voice.problem == nil && voice.state == .listening)
  voice.stop(.toggle)
}

@MainActor
@Test(arguments: [
  VoiceError.microphoneDenied, .noMicrophone, .noLanguage, .modelMissing,
  .usageMissing, .conversionFailed, .inputChanged, .microphoneStartFailed,
])
func voiceFailuresStopCaptureAndExplainTheProblem(_ error: VoiceError) async {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in Issue.record("Failure wrote input") })
  voice.toggle()
  fake.feeds[0].finish(throwing: error)
  #expect(await eventually { voice.problem != nil })
  #expect(voice.state == .idle && fake.stops == 1)
  #expect(voice.problem == error.description)
}

@MainActor @Test func unexpectedVoiceErrorsAreReadableAndRetryable() async {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.toggle()
  fake.feeds[0].finish(throwing: NSError(domain: "internal", code: 42))
  #expect(await eventually { voice.problem == "Couldn't listen. Try again." })
  voice.toggle()
  #expect(voice.problem == nil && voice.state == .starting && fake.feeds.count == 2)
  voice.stop(.toggle)
}

@MainActor @Test func microphoneStartupTimesOutAndFreshCaptureCanListen() async throws {
  let stuck = FakeTranscriber()
  let fresh = FakeTranscriber()
  let (closing, finish) = AsyncStream.makeStream(of: Never.self)
  defer { finish.finish() }
  stuck.shutdown = closing
  var creations = 0
  let voice = VoiceInput(
    transcriber: {
      creations += 1
      return creations == 1 ? stuck : fresh
    }, write: { _ in Issue.record("Unexpected transcript") })
  voice.startupDuration = .milliseconds(30)
  voice.shutdownDuration = .milliseconds(30)
  voice.noSpeechDuration = .seconds(60)
  voice.toggle()
  stuck.feeds[0].yield(.openingMicrophone(.now))
  #expect(await eventually(within: .seconds(15)) { voice.problem == "Microphone didn't start. Try again." })
  #expect(voice.state == .idle && stuck.stops == 1)

  voice.startupDuration = .seconds(60)
  voice.toggle()
  try #require(await eventually(within: .seconds(15)) { fresh.feeds.count == 1 })
  fresh.feeds[0].yield(.openingMicrophone(.now))
  fresh.feeds[0].yield(.audio(.now))
  #expect(await eventually(within: .seconds(15)) { voice.state == .listening })
  #expect(creations == 2 && stuck.feeds.count == 1 && voice.problem == nil)
  voice.stop(.toggle)
}

@MainActor @Test func microphoneShutdownCanStallAfterListeningWithoutBlockingReopen() async throws {
  let stuck = FakeTranscriber()
  let fresh = FakeTranscriber()
  let (closing, finish) = AsyncStream.makeStream(of: Never.self)
  defer { finish.finish() }
  stuck.shutdown = closing
  var next = stuck
  let voice = VoiceInput(transcriber: { next }, write: { _ in })
  voice.startupDuration = .seconds(60)
  voice.shutdownDuration = .milliseconds(40)
  voice.noSpeechDuration = .seconds(60)
  voice.toggle()
  stuck.feeds[0].yield(.audio(.now))
  #expect(await eventually(within: .seconds(15)) { voice.state == .listening })
  voice.stop(.hidden)
  next = fresh
  voice.arm()
  #expect(voice.state == .starting && fresh.feeds.isEmpty)
  try #require(await eventually(within: .seconds(15)) { fresh.feeds.count == 1 })
  fresh.feeds[0].yield(.audio(.now))
  #expect(await eventually(within: .seconds(15)) { voice.state == .listening })
  #expect(voice.problem == nil)
  voice.stop(.toggle)
}

@MainActor @Test func voiceSilenceAfterSpeechIsBounded() async {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.toggle()
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .listening })
  voice.silenceDuration = .milliseconds(15)
  fake.feeds[0].yield(.transcript("hello"))
  #expect(await eventually { voice.state == .idle })
  #expect(voice.problem == nil && fake.stops == 1)
}

@MainActor @Test func listeningStopsQuietlyWhenNothingIsSaidAtFirst() async throws {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.silenceDuration = .seconds(30)
  voice.noSpeechDuration = .milliseconds(15)
  voice.startupDuration = .seconds(60)
  voice.toggle()
  fake.feeds[0].yield(.openingMicrophone(.now))
  try await Task.sleep(for: .milliseconds(80))
  #expect(voice.state == .starting && fake.stops == 0)
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .idle })
  #expect(voice.problem == nil && fake.stops == 1)
  // After a first transcript only the inactivity limit applies.
  voice.noSpeechDuration = .seconds(30)
  voice.toggle()
  fake.feeds[1].yield(.audio(.now))
  #expect(await eventually { voice.state == .listening })
  voice.noSpeechDuration = .milliseconds(15)
  fake.feeds[1].yield(.transcript("hello"))
  try await Task.sleep(for: .milliseconds(80))
  #expect(voice.state == .listening && fake.stops == 1)
  voice.stop(.toggle)
}

@MainActor @Test func continuousVoiceHasAHardLimit() async {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.silenceDuration = .seconds(30)
  voice.maximumDuration = .milliseconds(15)
  voice.toggle()
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .idle })
  #expect(fake.stops == 1)
}

@MainActor @Test func openingWithoutAutomaticListeningStillOffersManualDictation() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  var constructions = 0
  let (model, controller) = voicedPanel(
    in: folder,
    transcriber: {
      constructions += 1
      return fake
    })
  model.store.update { $0.voice.listenOnOpen = false }
  controller.show(orderFront: false)
  #expect(constructions == 0 && controller.input.voice == nil && controller.input.offersVoice)
  controller.input.toggle()
  #expect(controller.input.status == "Starting voice…")
  let feed = try #require(fake.feeds.first)
  feed.yield(.audio(.now))
  feed.yield(.transcript("2+2."))
  #expect(await eventually { model.navigator.input == "2+2" })
  #expect(controller.input.status == "Listening…" && fake.bluetoothAllowed == [true])
  await controller.finish()
}

@MainActor @Test(arguments: [PaletteKeyAction.passThrough, .edit(.paste), .dismiss, .run, .send])
func voiceKeysStopBeforeNormalInputAndSubmission(_ action: PaletteKeyAction) async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  controller.input.toggle()
  fake.feeds[0].yield(.audio(.now))
  fake.feeds[0].yield(.transcript("spoken"))
  #expect(await eventually { model.navigator.input == "spoken" })
  let panel = RoutingPanel()
  let target = KeyRecorder(controller.input)
  panel.target = target
  let (code, text, flags): (UInt16, String, NSEvent.ModifierFlags) =
    switch action {
    case .passThrough: (0, "a", [])
    case .edit: (9, "v", .command)
    case .dismiss: (53, "\u{1b}", [])
    case .run: (36, "\r", [])
    default: (36, "\r", .command)
    }
  _ = panel.route(voiceKey(code, text, flags))
  #expect(target.routed == (action == .run || action == .send ? action : nil))
  #expect(controller.input.voice?.state == .idle && fake.stops == 1 && model.navigator.input == "spoken")
  _ = panel.route(voiceKey(53, "\u{1b}"))
  #expect(target.routed == .dismiss)  // Second Escape reaches ordinary navigation.
  #expect(!panel.isVisible)
  model.navigator.editInput("typed")
  fake.feeds[0].yield(.transcript("late"))
  await Task.yield()
  #expect(model.navigator.input == "typed")
  await controller.finish()
}

@MainActor @Test func fieldEditsPanelHideAndShutdownStopVoice() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  controller.show(orderFront: false, listen: false)
  controller.input.toggle()
  controller.input.edit("typed directly")
  #expect(controller.input.voice?.state == .idle && fake.stops == 1)
  controller.input.toggle()
  controller.hide()
  #expect(controller.input.voice?.state == .idle && fake.stops == 2 && model.navigator.input.isEmpty)
  controller.input.toggle()
  await controller.finish()
  #expect(controller.input.voice?.state == .idle && fake.stops == 3)
}

@MainActor @Test func spokenConversationFollowUpUsesExistingInput() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  try await finishTurn(model, "First", "Answer")
  let client = FakeAgent()
  model.agent.connect = { _, _, _ in client }
  controller.input.toggle()
  fake.feeds[0].yield(.audio(.now))
  fake.feeds[0].yield(.transcript("Why?"))
  #expect(await eventually { model.navigator.input == "Why?" })
  #expect(model.agent.question == "First" && !model.agent.busy)
  model.navigator.send()
  #expect(await eventually { client.running })
  #expect(model.agent.question == "Why?" && model.navigator.input.isEmpty && fake.stops == 1)
  client.end()
  await controller.finish()
}

@Test func voiceConfigurationAndLanguageChoice() throws {
  for json in ["{}", #"{"voice":{}}"#, #"{"voice":{"enabled":true}}"#] {
    #expect(try JSONDecoder().decode(Configuration.self, from: Data(json.utf8)).voice.listenOnOpen)
  }
  #expect(
    try !JSONDecoder().decode(Configuration.self, from: Data(#"{"voice":{"enabled":false}}"#.utf8)).voice
      .listenOnOpen)
  let data = Data(#"{"voice":{"enabled":true}}"#.utf8)
  let config = try JSONDecoder().decode(Configuration.self, from: data)
  #expect(config.voice.listenOnOpen)
  #expect(
    try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config)) == config)
  #expect(throws: (any Error).self) {
    try JSONDecoder().decode(Configuration.self, from: Data(#"{"voice":{"enabled":"yes"}}"#.utf8))
  }
  let supported = ["en-SG", "en-US", "de-DE", "en-GB"].map(Locale.init(identifier:))
  #expect(VoiceLanguage.choose(preferred: ["en-DE"], supported: supported)?.identifier == "en-US")
  #expect(
    VoiceLanguage.choose(preferred: ["de-AT", "en-US"], supported: supported)?.identifier == "de-DE"
  )
  #expect(VoiceLanguage.choose(preferred: ["en-GB"], supported: supported)?.identifier == "en-GB")
  #expect(VoiceLanguage.choose(preferred: ["xx"], supported: supported) == nil)
  #expect(Transcript.searchText("  Safari。... ") == "Safari")
}

@Test func commandLHasNoVoiceShortcut() {
  #expect(
    PaletteKeyAction.decide(keyCode: 37, characters: "l", modifiers: .command, hasMarkedText: false)
      == .consume)
  #expect(
    PaletteKeyAction.decide(keyCode: 37, characters: "l", modifiers: .command, hasMarkedText: true)
      == .passThrough)
}

@MainActor @Test func atomicVoiceConfigReloadChangesOnlyTheNextOpen() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  let url = model.store.url
  try Configuration().save(at: url)
  model.store.start()
  controller.show(orderFront: false)
  // Longer than this test can take under a loaded full-suite run, so silence never ends listening.
  controller.input.voice?.noSpeechDuration = .seconds(600)
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { controller.input.voice?.state == .listening })
  try Data(#"{"voice":{"enabled":"yes"}}"#.utf8).write(to: url, options: .atomic)
  #expect(await eventually { model.store.problem != nil })
  #expect(model.configuration.voice.listenOnOpen && controller.input.voice?.active == true && fake.stops == 0)
  try Data(#"{"voice":{"enabled":false}}"#.utf8).write(to: url, options: .atomic)
  #expect(await eventually { model.store.problem == nil && !model.configuration.voice.listenOnOpen })
  #expect(controller.input.status == "Listening…" && fake.stops == 0)
  controller.hide()
  controller.show(orderFront: false)
  #expect(controller.input.offersVoice && !controller.input.speaking && fake.feeds.count == 1)
  try Data("{}".utf8).write(to: url, options: .atomic)
  #expect(await eventually { model.configuration.voice.listenOnOpen })
  #expect(!controller.input.speaking && fake.feeds.count == 1)
  controller.hide()
  controller.show(orderFront: false)
  #expect(controller.input.speaking)
  #expect(await eventually { fake.bluetoothAllowed == [false, false] })
  await controller.finish()
}

@MainActor @Test func dictationFlowsThroughRealExtensionPatternsAndCommandInput() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  _ = try extensionFolder(
    folder, script: answering("spoken result"), fields: ["match": "^voice .+$"])
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  model.store.update { $0.providers = [.init("extension:test")] }
  await model.extensions.reload()
  controller.input.toggle()
  fake.feeds[0].yield(.audio(.now))
  fake.feeds[0].yield(.transcript("voice search"))
  #expect(await eventually { model.navigator.input == "voice search" })
  await model.navigator.settled()
  #expect(model.navigator.results.first?.row.title == "spoken result")
  #expect(model.agent.question.isEmpty && !model.agent.active)
  model.navigator.input = "test"
  await model.navigator.settled()
  model.navigator.select(model.navigator.results.first { $0.provider == "extension:test" }?.id)
  let panel = RoutingPanel()
  let target = KeyRecorder(controller.input) { if $0 == .run { #expect(model.activateReturn()) } }
  panel.target = target
  #expect(panel.route(voiceKey(36, "\r")))
  #expect(controller.input.voice?.state == .idle)
  controller.input.toggle()
  fake.feeds[1].yield(.audio(.now))
  fake.feeds[1].yield(.transcript("command words"))
  #expect(await eventually { model.navigator.input == "command words" })
  await model.navigator.settled()
  #expect(
    model.navigator.command?.id == "extension:test"
      && model.navigator.results.first?.row.title == "spoken result")
  await controller.finish()
}

@MainActor @Test func listeningUsesTheRealStateMachineWithoutHardware() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  controller.show(orderFront: false)
  fake.feeds[0].yield(.audio(.now))
  fake.feeds[0].yield(.transcript("How do rainbows form?"))
  #expect(
    await eventually {
      controller.input.voice?.state == .listening && model.navigator.input.contains("rainbows")
    })
  controller.hide()
  #expect(controller.input.voice?.state == .idle)
  await controller.finish()
}

/// The panel's key target with what navigation does replaced by a record: dictation still hears each key
/// first, as the panel's own target lets it.
@MainActor final class KeyRecorder: PaletteKeyTarget {
  let input: PanelInput
  var routed: PaletteKeyAction?
  let onAction: (PaletteKeyAction) -> Void
  init(_ input: PanelInput, onAction: @escaping (PaletteKeyAction) -> Void = { _ in }) {
    self.input = input
    self.onAction = onAction
  }
  var permissionPending: Bool { false }
  var hasFields: Bool { false }
  func handle(_ action: PaletteKeyAction) -> Bool {
    if input.keyPressed(action) { return true }
    switch action {
    case .edit, .consume, .passThrough: return false
    default:
      routed = action
      onAction(action)
      return true
    }
  }
}

@MainActor final class RoutingPanel: PalettePanel {
  var routedKey = true
  override var isKeyWindow: Bool { routedKey }  // Route only; never become key or order front.
}
@MainActor func voiceKey(
  _ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false
) -> NSEvent {
  _ = NSApplication.shared
  return NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
    characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: code)!
}

@MainActor @Test func losingSpeechAvailabilityStopsBeforeAnotherTranscript() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let client = FakeAgent()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  model.agent.connect = { _, _, _ in client }
  controller.input.toggle()
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { controller.input.voice?.state == .listening })
  model.navigator.send("Busy now")
  #expect(!model.agent.takesSpeech && controller.input.voice?.state == .idle && fake.stops == 1)
  await controller.finish()
}

@Test func analyzerNeedsOnlyMicrophoneUsageDescription() throws {
  try AppleTranscriber.validateUsage(["NSMicrophoneUsageDescription": "Speak into Wicket"])
  for info: [String: Any] in [[:], ["NSMicrophoneUsageDescription": ""]] {
    #expect(throws: VoiceError.self) { try AppleTranscriber.validateUsage(info) }
  }
}

@Test(arguments: ["zh-CN", "zh-TW", "ja-JP"])
func eastAsianSegmentsKeepNativeWordBoundaries(_ language: String) {
  var transcript = Transcript(locale: Locale(identifier: language))
  transcript.apply("今天", isFinal: true)
  transcript.apply(" 天气", isFinal: false)
  #expect(transcript.text == "今天天气")
  transcript.apply(" 很好", isFinal: true)
  transcript.apply("。", isFinal: false)
  #expect(transcript.text == "今天很好。")
  var english = Transcript(locale: Locale(identifier: "en-US"))
  english.apply("Hello", isFinal: true)
  english.apply("world", isFinal: false)
  #expect(english.text == "Hello world")
}

@MainActor @Test func ordinaryFakeStopsTerminateTheirStream() {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.toggle()
  voice.stop(.toggle)
  if case .terminated = fake.feeds[0].yield(.audio(.now)) {
  } else {
    Issue.record("Stopped fake left its stream open")
  }
}

@MainActor @Test func openTypingHideAndReopenOwnTheMicrophone() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  // Controller stays hidden; these checks never post keys or order a window.
  controller.show(orderFront: false)
  #expect(controller.input.voice?.state == .starting && fake.feeds.count == 1)
  // Queue both updates before the first key. The consumer has not run yet.
  fake.feeds[0].yield(.audio(.now))
  fake.feeds[0].yield(.transcript("late speech"))
  #expect(controller.panel.route(voiceKey(125, "")))  // Arrow does not edit the field.
  #expect(controller.input.voice?.state == .idle && fake.stops == 1)
  let field = try #require(controller.panel.field)
  #expect(!controller.panel.route(voiceKey(0, "a")))
  let editor = try #require(field.currentEditor() as? NSTextView)
  editor.insertText("a", replacementRange: editor.selectedRange())
  await Task.yield()
  #expect(model.navigator.input == "a" && controller.input.voice?.state == .idle && fake.stops == 1)
  controller.hide()
  controller.show(orderFront: false)
  #expect(controller.input.voice?.state == .starting && fake.feeds.count == 2)
  fake.feeds[1].yield(.audio(.now))
  fake.feeds[1].yield(.transcript("Open Safari."))
  #expect(await eventually { model.navigator.input == "Open Safari" })
  #expect(!model.agent.active)
  controller.hide()
  #expect(controller.input.voice?.state == .idle && fake.stops == 2 && model.navigator.input.isEmpty)
  model.store.update { $0.voice.listenOnOpen = false }
  controller.show(orderFront: false)
  #expect(controller.input.voice?.state == .idle && fake.feeds.count == 2)
  await controller.finish()
}

@MainActor @Test func permissionDenialIsQuietAcrossOpensAndTypingStillWorks() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let panel = RekeyingPanel()
  let (model, controller) = voicedPanel(in: folder, panel: panel, transcriber: { fake })
  controller.show()
  fake.feeds[0].yield(.permission(true))
  #expect(await eventually { controller.input.voice?.requestingPermission == true })
  fake.feeds[0].yield(.permission(false))
  fake.feeds[0].finish(throwing: VoiceError.microphoneDenied)
  #expect(await eventually { controller.input.voice?.problem == VoiceError.microphoneDenied.description })
  #expect(panel.keys == 1 && controller.input.voice?.requestingPermission == false)
  controller.hide()
  controller.show()
  model.navigator.editInput("typed normally")
  #expect(fake.feeds.count == 1 && model.navigator.input == "typed normally")
  #expect(controller.input.voice?.problem == VoiceError.microphoneDenied.description)
  // An intentional mic click retries after the user changes System Settings.
  controller.input.toggle()
  fake.feeds[1].yield(.audio(.now))
  #expect(await eventually { controller.input.voice?.state == .listening })
  controller.hide()
  controller.show()
  #expect(fake.feeds.count == 3)
  await controller.finish()
}

/// Counts the panel taking the keys back after the consent dialog. It says it is visible from showing to
/// hiding, as the panel is while the dialog borrows the keys, without ordering a window.
@MainActor final class RekeyingPanel: PalettePanel {
  var keys = 0
  private var ordered = false
  override var isVisible: Bool { ordered }
  override func makeKeyAndOrderFront(_ sender: Any?) { ordered = true }
  override func orderFrontRegardless() { ordered = true }
  override func orderOut(_ sender: Any?) { ordered = false }
  override func makeKey() { keys += 1 }
}

@MainActor @Test func armedNoiseKeepsTextAndEscapeClosesNormally() async {
  let fake = FakeTranscriber()
  var input = "existing input"
  let voice = VoiceInput(transcriber: { fake }, write: { input = $0 })
  voice.arm()
  fake.feeds[0].yield(.audio(.now))
  for noise in ["", "  ", "…", "-", "。..."] { fake.feeds[0].yield(.transcript(noise)) }
  #expect(await eventually { voice.state == .listening })
  #expect(input == "existing input")
  #expect(voice.keyPressed(isEscape: true))
  #expect(voice.state == .idle && fake.stops == 1)
}

@MainActor @Test(arguments: [false, true])
func onlyThePermissionDialogBorrowsFocusDuringStartup(_ permission: Bool) async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  controller.show(orderFront: false)
  if permission {
    fake.feeds[0].yield(.permission(true))
    #expect(await eventually { controller.input.voice?.requestingPermission == true })
  }
  model.navigator.input = "kept through consent"
  controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
  #expect(controller.input.voice?.active == permission)
  if permission {
    fake.feeds[0].yield(.permission(false))
    fake.feeds[0].yield(.audio(.now))
    #expect(await eventually { controller.input.voice?.state == .listening })
    #expect(model.navigator.input == "kept through consent")
  } else {
    #expect(model.navigator.input.isEmpty)
  }
  await controller.finish()
}

/// Past the hard limit the transcript itself stops capture, so a steady stream of speech (or a TV) cannot
/// keep replacing the timer before it runs: the next buffered transcript is never written.
@MainActor @Test func transcriptActivityCannotExtendTheHardLimit() async throws {
  let fake = FakeTranscriber()
  var written: [String] = []
  let voice = VoiceInput(transcriber: { fake }, write: { written.append($0) })
  voice.silenceDuration = .seconds(30)
  voice.noSpeechDuration = .seconds(30)
  voice.toggle()
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .listening })
  voice.maximumDuration = .zero
  fake.feeds[0].yield(.transcript("one"))
  fake.feeds[0].yield(.transcript("two"))
  #expect(await eventually { !voice.active })
  #expect(written == ["one"] && fake.stops == 1 && voice.problem == nil)
}

@MainActor @Test func slowPermissionAndSpeechPreflightLeaveTimeToOpenTheMicrophone() async throws {
  let fake = FakeTranscriber()
  let voice = VoiceInput(transcriber: { fake }, write: { _ in })
  voice.startupDuration = .milliseconds(30)
  voice.noSpeechDuration = .seconds(60)
  var restored = 0
  voice.onPermissionFinished = { restored += 1 }
  voice.arm()
  fake.feeds[0].yield(.permission(true))
  try #require(await eventually { voice.requestingPermission })
  try await Task.sleep(for: .milliseconds(100))
  #expect(voice.state == .starting && voice.requestingPermission && fake.stops == 0)

  fake.feeds[0].yield(.permission(false))
  try #require(await eventually { restored == 1 })
  try await Task.sleep(for: .milliseconds(100))
  #expect(voice.state == .starting && !voice.requestingPermission && fake.stops == 0)
  fake.feeds[0].yield(.openingMicrophone(.now))
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { voice.state == .listening })
  #expect(voice.problem == nil)
  voice.stop(.toggle)
}

@MainActor @Test func loginLaunchPreparesLayoutWithoutShowingOrListening() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let fake = FakeTranscriber()
  let panel = FrontRecordingPanel()
  panel.onFront = { Issue.record("The login launch tried to show the panel") }
  let (_, controller) = voicedPanel(in: root, panel: panel, transcriber: { fake })
  let responder = panel.firstResponder
  let event = NSAppleEventDescriptor(
    eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
  event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
  controller.showOnLaunch(event, orderFront: false)
  #expect(panel.frame == .zero)
  try #require(await eventually { panel.frame.width == PaletteLayout.width && panel.field != nil })
  #expect(!controller.isShown && !panel.isVisible)
  #expect(panel.firstResponder === responder)
  #expect(controller.input.voice == nil && fake.feeds.isEmpty)
  controller.showOnLaunch(nil, orderFront: false)
  #expect(controller.panel.frame != .zero && controller.input.voice == nil && fake.feeds.isEmpty)
  controller.hide()
  controller.show(orderFront: false)
  #expect(controller.input.voice?.active == true && fake.feeds.count == 1)
  controller.hide()
  await controller.finish()
}

@MainActor @Test func partialSpeechUpdatesBuiltinsButExtensionsWaitForSettledInput() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let log = root.appending(path: "requests.txt")
  let encoder = JSONEncoder()
  encoder.outputFormatting = .withoutEscapingSlashes
  let path = String(data: try encoder.encode(log.path), encoding: .utf8)!
  _ = try extensionFolder(
    root,
    script:
      "import json,sys\nr=json.load(sys.stdin)\nopen(\(path),'a').write(r['input']+'\\n')\nprint(json.dumps({'items':[]}))",
    fields: ["match": ".+", "command": ["/usr/bin/python3", "main.sh"]])
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: root, transcriber: { fake })
  model.store.update { $0.providers = [.init("extension:test")] }
  await model.extensions.reload()
  await model.navigator.settled()
  controller.input.arm()
  fake.feeds[0].yield(.audio(.now))
  for number in 1...4 {
    fake.feeds[0].yield(.transcript("2+\(number)"))
    #expect(await eventually { model.navigator.input == "2+\(number)" })
    try await Task.sleep(for: .milliseconds(80))
    #expect(!FileManager.default.fileExists(atPath: log.path))
  }
  await model.navigator.settled()
  #expect(try String(contentsOf: log, encoding: .utf8) == "2+4\n")
  await controller.finish()
}

@MainActor @Test func hideIsImmediateEvenWhenVoiceShutdownHangs() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let fake = FakeTranscriber()
  let (closing, finish) = AsyncStream.makeStream(of: Never.self)
  var closed = false
  fake.shutdown = closing
  let panel = HideOrderPanel()
  let (_, controller) = voicedPanel(in: root, panel: panel, transcriber: { fake })
  panel.onHide = { #expect(!closed && fake.stops >= 1) }
  controller.show(orderFront: false)
  controller.hide()
  #expect(fake.stops == 1 && panel.hides == 1)
  controller.show(orderFront: false, listen: false)
  controller.hide()
  #expect(panel.hides == 2)
  let waiter = Task {
    await controller.input.voice?.shutdown?.value
    closed = true
  }
  // The main actor still runs while shutdown is suspended. No window is ordered front.
  finish.finish()
  await waiter.value
  #expect(await eventually { closed })
  await controller.finish()
}

@MainActor private final class HideOrderPanel: PalettePanel {
  var hides = 0
  var onHide: () -> Void = {}
  override func orderOut(_ sender: Any?) {
    onHide()
    hides += 1
  }
}

@MainActor @Test func reopeningWaitsForPreviousCaptureShutdownBeforeListening() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let fake = FakeTranscriber()
  let (closing, finish) = AsyncStream.makeStream(of: Never.self)
  fake.shutdown = closing
  let (_, controller) = voicedPanel(in: root, transcriber: { fake })
  controller.show(orderFront: false)
  let voice = controller.input.voice
  voice?.shutdownDuration = .seconds(60)
  voice?.startupDuration = .seconds(60)
  controller.hide()
  #expect(controller.input.voice === voice && voice?.state == .idle)
  controller.show(orderFront: false)
  #expect(controller.input.voice === voice)
  await Task.yield()
  #expect(fake.feeds.count == 1)
  finish.finish()
  #expect(await eventually(within: .seconds(15)) { fake.feeds.count == 2 })
  await controller.finish()
}

/// Without listening on open, a failed mic click's error ends with the visit instead of covering the
/// launcher's status on every later open.
@MainActor @Test func aManualDictationErrorEndsWithTheVisit() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: folder, transcriber: { fake })
  model.store.update { $0.voice.listenOnOpen = false }
  controller.show(orderFront: false)
  controller.input.toggle()
  fake.feeds[0].finish(throwing: VoiceError.noMicrophone)
  #expect(await eventually { controller.input.status == VoiceError.noMicrophone.description })
  controller.hide()
  controller.show(orderFront: false)
  #expect(controller.input.status == nil && fake.feeds.count == 1)
  await controller.finish()
}

@MainActor @Test func arrivingAtSettingsStopsListeningButItsMicAndAConversationOverItStillListen()
  async throws
{
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  let fake = FakeTranscriber()
  let input = PanelInput(
    navigator: model.navigator, agent: model.agent, store: model.store,
    transcriber: { fake }, permissionFinished: {})
  input.arm()
  #expect(input.speaking)
  // A hotkey or link opens Settings over the listening panel.
  model.navigator.go(SettingsCommand.address(""))
  await model.navigator.settled()
  input.screensChanged()
  input.arm()
  #expect(model.navigator.visibleCommand?.id == "settings" && !input.speaking)
  // Settings' own mic dictates on demand, across the screen changes dictation makes.
  input.toggle()
  input.screensChanged()
  #expect(input.speaking)
  input.stop(.hidden)
  // A conversation asked from Settings is the screen in front, so reopening onto it listens again.
  model.navigator.askAgent()
  input.arm()
  #expect(input.speaking)
  await input.finish()
  await model.finish()
}
