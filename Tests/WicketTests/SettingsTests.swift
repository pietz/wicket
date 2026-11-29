import AppKit
import Carbon.HIToolbox
import Testing

@testable import WicketApp

private func withSettings(_ json: String = "{}", _ test: (ConfigurationFile) throws -> Void) throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let file = ConfigurationFile(url: root.appending(path: "config.json"))
  try Data(json.utf8).write(to: file.url)
  try test(file)
}

@Test func settingsPreserveUnknownKeysAndTheWrittenProviderList() throws {
  try withSettings(
    #"{"future":{"list":[1,true,"x"]},"voice":{"future":42},"agent":{"future":"keep"},"providers":[{"id":"apps","enabled":true,"future":7},{"id":"extension:test","enabled":false},{"id":"math","enabled":true}]}"#
  ) { file in
    try file.set("enabled", to: false, in: "voice")
    // An earlier version's microphone choice is kept in the file and ignored.
    try file.set("microphone", to: "stable-uid", in: "voice")
    #expect(try Configuration.load(at: file.url).voice == Configuration.Voice(listenOnOpen: false))
    try file.set("model", to: "sonnet", in: "agent")
    try file.setProvider("apps", enabled: false)
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
    #expect(json["future"] == .object("list", .array([.number(1), .bool(true), .string("x")])))
    #expect(json["voice"]["future"] == .number(42))
    #expect(json["voice"]["microphone"] == .string("stable-uid"))
    #expect(json["agent"]["future"] == .string("keep"))
    #expect(json["providers"].array[0]["future"] == .number(7))
    #expect(try Configuration.load(at: file.url).providers.map(\.id) == ["apps", "extension:test", "math"])
  }
}

@Test func settingsWriteEachValueAndSwitchAgentWithoutCarryingOptions() throws {
  try withSettings { file in
    #expect(try !Configuration.load(at: file.url).resultsOnlyWhenTyping)
    try file.set("resultsOnlyWhenTyping", to: true)
    try file.set("hotkey", to: "ctrl+option+k")
    try file.set("transparency", to: 0.65)
    try file.set("enabled", to: false, in: "voice")
    try file.selectAgent("codex")
    for (key, value) in [("model", "gpt-6"), ("effort", "high"), ("mode", "workspace-write")] {
      try file.set(key, to: value, in: "agent")
    }
    try file.setProvider("files", enabled: false)
    try file.setProvider("extension:new", enabled: true)
    let config = try Configuration.load(at: file.url)
    #expect(config.resultsOnlyWhenTyping)
    #expect(config.hotkey == (try Shortcut("ctrl+option+k")))
    #expect(config.transparency == 0.65 && !config.voice.listenOnOpen)
    #expect(config.agent.agent == .codex && config.agent.model == "gpt-6")
    #expect(config.agent.effort == "high" && config.agent.mode == "workspace-write")
    #expect(config.providers == [.init("files", enabled: false)])
    #expect(config.isEnabled("extension:new", extensions: ["extension:new"]))
    try file.set("model", to: nil, in: "agent")
    #expect(try Configuration.load(at: file.url).agent.model == nil)
    try file.selectAgent("claude")
    #expect(try Configuration.load(at: file.url).agent == AgentConfiguration())
  }
}

@Test func resettingSettingsRemovesOnlyTheirOverrides() throws {
  try withSettings(
    #"{"appearance":"dark","textSize":"medium","voice":{"enabled":false,"microphone":"keep"},"agent":{"streamAnswers":false},"providers":[{"id":"apps","enabled":false,"future":7},{"id":"clipboard","enabled":false}]}"#
  ) { file in
    try file.set("appearance", to: Configuration().appearance.rawValue)
    try file.set("enabled", to: Configuration().voice.listenOnOpen, in: "voice")
    try file.set("streamAnswers", to: Configuration().agent.streamAnswers, in: "agent")
    try file.setProvider("apps", enabled: true)
    let written = try Data(contentsOf: file.url)
    let expected =
      #"{"textSize":"medium","voice":{"microphone":"keep"},"providers":[{"id":"apps","future":7},{"id":"clipboard","enabled":false}]}"#
    #expect(
      try JSONDecoder().decode(JSONValue.self, from: written)
        == JSONDecoder().decode(JSONValue.self, from: Data(expected.utf8)))
    #expect(try Configuration.load(at: file.url).isEnabled("apps", extensions: []))
  }
  try withSettings { file in
    try file.setProvider("clipboard", enabled: true)
    try file.setProvider("clipboard", enabled: false)
    try file.selectAgent("codex")
    try file.selectAgent("claude")
    let target = HotkeyTarget(target: "extension:echo")
    try file.bind(Shortcut("ctrl+k"), to: target)
    try file.bind(nil, to: target)
    #expect(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url)) == .object([:]))
  }
}

@Test(arguments: [180, 600, 900]) func retiredAnswerRetentionStepsLoadAsFiveMinutes(seconds: Int) throws {
  try withSettings(#"{"agent":{"answerRetentionSeconds":\#(seconds)}}"#) { file in
    let saved = try Configuration.load(at: file.url).agent
    #expect(saved.answerRetention == .fiveMinutes)
  }
}

@Test func answerRetentionPersistsAcrossAgentSwitchesAndRemovesTheDefaultOverride() throws {
  try withSettings(#"{"agent":{"future":"keep"}}"#) { file in
    let cases = AgentConfiguration.AnswerRetention.allCases
    #expect(cases.map(\.rawValue) == [0, 15, 30, 60, 300, -1])
    for retention in cases {
      try file.set("answerRetentionSeconds", to: retention.rawValue, in: "agent")
      #expect(try Configuration.load(at: file.url).agent.answerRetention == retention)
    }
    try file.selectAgent("codex")
    #expect(try Configuration.load(at: file.url).agent.answerRetention == .never)
    try file.set("answerRetentionSeconds", to: 60, in: "agent")
    let saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
    #expect(saved["agent"] == .object(["name": .string("codex"), "future": .string("keep")]))
  }
}

@Test(arguments: [
  (#"{"resultsOnlyWhenTyping":true}"#, true),
  (#"{"compactOnOpen":true}"#, true),
  (#"{"compactOnOpen":true,"resultsOnlyWhenTyping":false}"#, false),
  (#"{"compactOnOpen":false,"resultsOnlyWhenTyping":true}"#, true),
  (#"{"compactOnOpen":true,"resultsOnlyWhenTyping":null}"#, false),
])
func resultsOnlyWhenTypingReadsTheLegacyKeyOnlyWhenTheNewKeyIsAbsent(json: String, expected: Bool) throws {
  try withSettings(json) { file in
    let configuration = try Configuration.load(at: file.url)
    #expect(configuration.resultsOnlyWhenTyping == expected)
  }
}

@Test func savingOtherSettingsKeepsTheLegacyResultsPreference() throws {
  try withSettings(#"{"compactOnOpen":true,"future":42}"#) { file in
    try file.set("appearance", to: "dark")
    let written = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
    #expect(written["resultsOnlyWhenTyping"] == nil)
    #expect(written["compactOnOpen"] as? Bool == true)
    #expect(try Configuration.load(at: file.url).resultsOnlyWhenTyping)
    #expect(written["future"] as? Int == 42)
  }
}

@MainActor @Test func resultsOnlyWhenTypingToggleWritesOnlyTheNewKey() throws {
  try withSettings(#"{"compactOnOpen":true}"#) { file in
    let model = LauncherModel.testing(in: file.url.deletingLastPathComponent(), bundled: nil)
    model.store.start(watching: false)
    model.settingsCommand.loginStatus = { .notRegistered }
    let navigator = model.navigator
    navigator.go(SettingsCommand.address("general", focus: "field:resultsOnlyWhenTyping"))
    #expect(navigator.page?.fields["resultsOnlyWhenTyping"]?.value == "true")
    navigator.run()
    #expect(navigator.page?.fields["resultsOnlyWhenTyping"]?.value == "false")
    let written = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
    #expect(written["resultsOnlyWhenTyping"] == nil)
    #expect(written["compactOnOpen"] == nil)
  }
}

@Test func settingsReadFreshDiskAndRejectInvalidInputWithoutWriting() throws {
  try withSettings { file in
    try Data(#"{"external":true,"transparency":0.8}"#.utf8).write(to: file.url, options: .atomic)
    try file.set("enabled", to: false, in: "voice")
    let good = try Data(contentsOf: file.url)
    #expect(try Configuration.load(at: file.url).transparency == 0.8)
    #expect(try JSONDecoder().decode(JSONValue.self, from: good)["external"] == .bool(true))
    for (key, value) in [
      ("hotkey", "space" as Any), ("transparency", 2 as Any), ("providers", false as Any),
    ] {
      #expect(throws: (any Error).self) { try file.set(key, to: value) }
      #expect(try Data(contentsOf: file.url) == good)
    }
    try Data("{".utf8).write(to: file.url)
    #expect(throws: (any Error).self) { try file.set("hotkey", to: "option+k") }
    #expect(try Data(contentsOf: file.url) == Data("{".utf8))
  }
}

@MainActor @Test func settingsLiveReloadAndSharedErrorAndReportedOptions() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let store = ConfigurationStore(url: root.appending(path: "config.json"))
  var launcherProblem: String?
  store.onChange = { [weak store] _ in launcherProblem = store?.problem }
  store.start()
  #expect(await eventually { FileManager.default.fileExists(atPath: store.url.path) })
  try AgentDiscovery.save([AgentModel(id: "reported-only")], agent: .claude, in: root)
  #expect(await eventually { store.models.map(\.id) == ["reported-only"] })
  try Data(#"{"voice":{"enabled":false},"hotkey":"ctrl+k"}"#.utf8).write(to: store.url, options: .atomic)
  #expect(
    await eventually {
      !store.configuration.voice.listenOnOpen && store.configuration.hotkey.description == "ctrl+k"
    })
  try Data("{".utf8).write(to: store.url, options: .atomic)
  #expect(await eventually { store.problem != nil })
  #expect(store.problem == launcherProblem && !store.configuration.voice.listenOnOpen)
  store.change { try $0.set("enabled", to: true, in: "voice") }
  #expect(store.problem == launcherProblem)
  try Data(#"{"agent":{"name":"codex"}}"#.utf8).write(to: store.url, options: .atomic)
  #expect(
    await eventually {
      store.problem == nil && store.configuration.agent.agent == .codex && store.models.isEmpty
    })
}

@MainActor @Test func changeIsVisibleToTheModelImmediatelyAndInvalidEditsKeepTheLastGoodValue() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  #expect(model.store.change { try $0.set("textSize", to: "large") })
  #expect(model.store.configuration.textSize == .large && model.configuration.textSize == .large)
  try Data("{".utf8).write(to: model.store.url, options: .atomic)
  model.store.load()
  #expect(model.configuration.textSize == .large && model.problem?.hasPrefix("Config:") == true)
  model.store.update { $0.textSize = .small }
  #expect(model.configuration.textSize == .small && model.problem == nil)
}

@MainActor @Test func footerProblemPicksOneSourceInPriorityOrder() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  #expect(model.problem == nil)
  model.navigator.actionProblem = "paste"
  #expect(model.problem == "paste")
  model.installProblem = "install"
  #expect(model.problem == "install")
  model.store.hotkeyProblem = "hotkey"
  #expect(model.problem == "hotkey")
  try Data("{".utf8).write(to: model.store.url, options: .atomic)
  model.store.load()
  #expect(model.problem?.hasPrefix("Config:") == true)
  model.store.update { _ in }
  #expect(model.problem == "hotkey")
  model.navigator.actionProblem = nil
  #expect(model.problem == "hotkey")
  model.store.hotkeyProblem = nil
  #expect(model.problem == "install")
}

@MainActor @Test func settingsHotkeyConflictUsesExistingRegistrationResult() throws {
  let hotkey = HotKeyRegistration { shortcut in shortcut.key == "k" ? nil : Handle() }
  let store = ConfigurationStore(url: URL(fileURLWithPath: "/unused"))
  #expect(hotkey.apply(.default) == nil)
  store.hotkeyProblem = hotkey.apply(try Shortcut("ctrl+k"))
  #expect(store.hotkeyProblem?.contains("⌃K is in use") == true)
  #expect(store.hotkeyProblem?.contains("⌥Space still opens Wicket") == true)
  #expect(hotkey.inEffect == .default)
  hotkey.pause(true)
  #expect(hotkey.apply(.default) == nil)
  #expect(hotkey.inEffect == nil)  // Even an external reload must not register while recording.
  hotkey.pause(false)
  #expect(hotkey.apply(try Shortcut("ctrl+k"))?.contains("⌥Space still opens Wicket") == true)
  #expect(hotkey.inEffect == .default)
}

@Test func settingsWritesReadableDecimalsAndPaths() throws {
  try withSettings(#"{"future":"https://example.com/a"}"#) { file in
    try file.set("transparency", to: 0.65)
    try file.set("enabled", to: false, in: "voice")
    let text = try String(contentsOf: file.url, encoding: .utf8)
    #expect(text.contains("0.65") && !text.contains("0.65000000000000002"))
    #expect(text.contains("https://example.com/a"))
  }
}

@MainActor @Test func settingsWriteFailureLeavesValidConfigurationEditable() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = ConfigurationStore(url: root.appending(path: "config.json"))
  store.start()
  #expect(await eventually { FileManager.default.fileExists(atPath: store.url.path) })
  store.change { _ in throw CocoaError(.fileWriteNoPermission) }
  #expect(store.problem == nil && store.writeProblem != nil)
  store.change { try $0.set("enabled", to: false, in: "voice") }
  #expect(await eventually { !store.configuration.voice.listenOnOpen })
}

@MainActor @Test func hotkeyRegistersBeforePersistingAndConflictNeverWrites() throws {
  try withSettings { file in
    let store = ConfigurationStore(url: file.url)
    let original = try Data(contentsOf: file.url)
    var attempted: [Shortcut] = []
    let hotkey = HotKeyRegistration { shortcut in
      #expect((try? Data(contentsOf: file.url)) == original)
      attempted.append(shortcut)
      return shortcut.key == "k" ? nil : Handle()
    }
    store.applyHotkey = { hotkey.apply($0) }
    #expect(hotkey.apply(.default) == nil)
    store.setHotkey(try Shortcut("ctrl+k"))
    #expect(store.rejection?.problem != nil && hotkey.inEffect == .default)
    #expect(try Data(contentsOf: file.url) == original)
    for spelling in ["cmd+c", "cmd+v", "cmd+q", "cmd+w", "cmd+shift+z", "cmd+k"] {
      let count = attempted.count
      store.setHotkey(try Shortcut(spelling))
      #expect(store.rejection?.problem.contains("editing or app shortcut") == true)
      #expect(attempted.count == count)
      #expect(try Data(contentsOf: file.url) == original)
    }
    store.setHotkey(try Shortcut("ctrl+j"))
    #expect(store.rejection == nil && store.hotkeyProblem == nil)
    #expect(hotkey.inEffect == (try Shortcut("ctrl+j")))
    #expect(try Configuration.load(at: file.url).hotkey == (try Shortcut("ctrl+j")))
  }
}

@MainActor @Test func closingRecorderWindowRestoresHotkeyWithoutSwallowingMoreKeys() {
  _ = NSApplication.shared
  let window = NSWindow()
  let other = NSWindow()
  let recorder = ShortcutRecorder()
  var pauses: [Bool] = []
  recorder.start(
    in: window, pausing: { pauses.append($0) }, onRecord: { _ in Issue.record("Closing recorded a shortcut") }
  )
  NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: other)
  #expect(recorder.isRecording && pauses == [true])
  NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
  #expect(!recorder.isRecording && pauses == [true, false])
  recorder.stop()
  #expect(pauses == [true, false])
}

@MainActor @Test func deleteWhileRecordingRemovesTheTargetBinding() throws {
  _ = NSApplication.shared
  try withSettings { file in
    let target = HotkeyTarget(target: "extension:test")
    try file.bind(Shortcut("ctrl+k"), to: target)
    let store = ConfigurationStore(url: file.url)
    store.load()
    let recorder = ShortcutRecorder()
    recorder.record(target, store: store, pausing: { _ in })
    recorder.keyPressed(kVK_Delete, modifiers: [])
    #expect(!recorder.isRecording)
    #expect(try Configuration.load(at: file.url).hotkeys.isEmpty)
  }
}

@MainActor @Test func failedHotkeyWriteRestoresRegistrationAndAllowsRetry() throws {
  try withSettings { file in
    let store = ConfigurationStore(url: file.url)
    let hotkey = HotKeyRegistration { _ in Handle() }
    let original = try Data(contentsOf: file.url)
    let folder = file.url.deletingLastPathComponent()
    store.applyHotkey = { hotkey.apply($0) }
    #expect(hotkey.apply(.default) == nil)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    store.setHotkey(try Shortcut("ctrl+j"))
    #expect(store.writeProblem != nil && store.problem == nil && hotkey.inEffect == .default)
    #expect(try Data(contentsOf: file.url) == original)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    store.setHotkey(try Shortcut("ctrl+j"))
    #expect(store.writeProblem == nil)
    #expect(try Configuration.load(at: file.url).hotkey == (try Shortcut("ctrl+j")))
  }
}

@MainActor @Test func settingsResultOpensSettingsWithoutAnExtensionProvider() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.input = "Settings"
  #expect(model.navigator.results.map(\.provider) == ["settings"])
  #expect(model.navigator.selected?.row.title == "Settings" && model.activateReturn())
  #expect(model.navigator.command?.id == "settings" && !model.agent.active)
  model.navigator.input = "unmatched sentence"
  #expect(model.navigator.results.first?.row.title == "Ask agent")
  await model.finish()
}

@MainActor @Test func bundledExtensionsSupersedeExamplesWithoutChangingExistingInstalls() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  try ExtensionHost.installFiles(in: root)
  // Official extensions ship inside the app, so nothing is installed into extensions.
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "extensions").path).isEmpty)
  #expect(
    FileManager.default.fileExists(atPath: root.appending(path: "examples/canvas-controls/main.py").path))
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "examples").path).sorted()
      == ["agenda", "canvas-controls"])
  let agenda = root.appending(path: "examples/agenda")
  let manifest = try JSONDecoder().decode(
    ExtensionManifest.self, from: Data(contentsOf: agenda.appending(path: "wicket.json")))
  #expect(manifest.icon == "agenda.svg")
  #expect(FileManager.default.fileExists(atPath: agenda.appending(path: "agenda.svg").path))
  let names = ["currency", "quicklinks", "web-search"]
  let installed = try names.map { try extensionFolder(root, name: $0, script: "echo keep") }
  try ExtensionHost.installFiles(in: root)
  for folder in installed {
    #expect(try String(contentsOf: folder.appending(path: "main.sh"), encoding: .utf8) == "echo keep")
  }
  let (commands, problems, _) = ExtensionHost.discover(
    root.appending(path: "extensions"), bundled: bundledExtensions)
  #expect(problems.isEmpty)
  for name in names + ["units", "links-search"] {
    #expect(commands["extension:" + name] != nil)
  }
}

// MARK: - Extension settings

@Test func aManifestDeclaresTypedSettingsWithDefaults() throws {
  func manifest(_ json: String) throws -> ExtensionManifest {
    try JSONDecoder().decode(ExtensionManifest.self, from: Data(json.utf8))
  }
  let window = try manifest(
    #"{"contract":2,"name":"W","description":"Moves windows.","command":["./main"],"settings":[{"name":"gap","type":"number","description":"Window margin","placeholder":"Gap","default":"0"},{"name":"note","type":"text","description":"Note"}]}"#
  )
  #expect(window.description == "Moves windows." && window.settings.map(\.name) == ["gap", "note"])
  guard case .field(let gap) = window.settings[0], case .field(let note) = window.settings[1] else {
    Issue.record("Expected scalar settings")
    return
  }
  #expect(gap.default == "0" && note.placeholder == nil)
  for invalid in [
    #"{"contract":2,"name":"W","command":["x"],"settings":[{"name":"a","type":"text","description":"A"},{"name":"a","type":"text","description":"A"}]}"#,
    #"{"contract":2,"name":"W","command":["x"],"settings":[{"name":"","type":"text","description":"A"}]}"#,
    #"{"name":"W","items":[],"settings":[{"name":"a","type":"text","description":"A"}]}"#,
    #"{"contract":2,"name":"W","command":["x"],"fields":[{"name":"a","type":"text","description":"A","default":"1"}]}"#,
  ] {
    #expect(throws: (any Error).self) { try manifest(invalid) }
  }
}

@Test func extensionSettingsLiveInConfigAndEmptyValuesAreRemoved() throws {
  try withSettings(#"{"extensions":{"window":{"future":"keep"}}}"#) { file in
    try file.set("gap", to: "8", forExtension: "window")
    try file.set("unit", to: "km", forExtension: "units")
    #expect(
      try Configuration.load(at: file.url).extensions == [
        "window": .object(["future": .string("keep"), "gap": .string("8")]),
        "units": .object(["unit": .string("km")]),
      ])
    try file.set("unit", to: nil, forExtension: "units")
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
    #expect(json["extensions"]["units"] == .null && json["extensions"]["window"]["gap"] == .string("8"))
    // A malformed extension setting remains repairable without disabling the other settings.
    try Data(#"{"extensions":{"window":{"gap":8}}}"#.utf8).write(to: file.url)
    #expect(try Configuration.load(at: file.url).extensions["window"]?["gap"] == .number(8))
  }
}

@MainActor @Test func everyRequestCarriesTheExtensionsSettingsOverItsDefaults() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "echo", script: "cat > \"\(root.path)/request\"; echo done",
    fields: [
      "settings": [
        ["name": "gap", "type": "number", "description": "Gap", "default": "0"],
        [
          "name": "percent", "type": "number", "description": "Percent", "min": 0, "max": 100, "step": 5,
          "default": 90,
        ],
        ["name": "label", "type": "text", "description": "Label"],
        ["name": "enabled", "type": "bool", "description": "Enabled", "default": "false"],
        [
          "name": "layout", "type": "choice", "description": "Layout",
          "options": ["left", ["value": "right", "label": "Right side"]], "default": "left",
        ],
      ]
    ])
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  model.store.change { try $0.set("gap", to: "8", forExtension: "echo") }
  model.store.change { try $0.set("stale", to: "x", forExtension: "echo") }
  model.store.change { try $0.set("enabled", to: "true", forExtension: "echo") }
  model.store.change { try $0.set("layout", to: "right", forExtension: "echo") }
  model.store.change { try $0.set("percent", to: "92", forExtension: "echo") }
  await model.extensions.reload()
  let echo = try #require(model.extensions.commands["extension:echo"])
  _ = try await model.extensions.view(echo, request: ProviderRequest(input: ""))
  let request = try JSONDecoder().decode(
    ProviderRequest.self, from: Data(contentsOf: root.appending(path: "request")))
  #expect(
    request.settings == [
      "gap": .string("8"), "percent": .string("90"), "enabled": .string("true"), "layout": .string("right"),
    ])
}

@MainActor @Test func shadowBannerActionsUseTheLocalCopyAndRestoreBundledSettings() async throws {
  let root = try scratch()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let local = try extensionFolder(root, name: "window", fields: ["version": "0.9.0"])
  _ = try extensionFolder(root, name: "custom")
  let model = LauncherModel.testing(in: root, bundled: bundledExtensions)
  var config = Configuration()
  config.extensions = ["window": .object(["gap": .string("8")])]
  config.providers = [.init("extension:window", enabled: false)]
  config.hotkeys = [
    .init(
      keys: try Shortcut("ctrl+option+left"), target: HotkeyTarget(target: "extension:window", item: "left"))
  ]
  try config.save(at: model.store.url)
  model.store.start(watching: false)
  await model.extensions.reload()
  let host = model.extensions
  let id = "extension:window"
  let location = try #require(host.locations[id])
  let builtIn = try #require(location.bundledFolder)
  #expect(location.shadowsBuiltIn)
  #expect(host.commands[id]?.folder == location.localFolder)
  #expect(!Edition.sameFolder(builtIn, local))
  #expect(host.locations["extension:custom"]?.shadowsBuiltIn == false)
  #expect(host.locations["extension:calculator"]?.shadowsBuiltIn == false)

  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  nav.go(SettingsCommand.extensionAddress(id))
  let finder = try #require(nav.results.first { $0.row.title == "Show in Finder" })
  nav.select(finder.id)
  nav.run()
  guard case .run(let action, let from) = surface.effects.last, case .reveal(let revealed) = action.kind
  else { throw ExtensionFailure("Expected Show in Finder to reveal the local copy") }
  #expect(Edition.sameFolder(revealed, local) && from == finder)
  let merge = try #require(nav.results.first { $0.row.title == "Ask Agent to Merge" }?.row.actions.first)
  #expect(
    nav.page?.blocks.flatMap(\.rows).first { $0.title == "Local copy" }?
      .subtitle?.hasPrefix("Based on 0.9.0 · Built-in is") == true)
  nav.go(SettingsCommand.extensionAddress("extension:custom"))
  #expect(nav.results.contains { $0.row.title == "Move to Trash" })
  #expect(!nav.results.contains { $0.row.title == "Ask Agent to Merge" })
  nav.go(SettingsCommand.extensionAddress("extension:calculator"))
  #expect(!nav.results.contains { $0.row.title == "Move to Trash" || $0.row.title == "Ask Agent to Merge" })
  nav.go(SettingsCommand.extensionAddress(id))

  let prior = FakeAgent()
  model.agent.connect = { _, _, _ in prior }
  nav.send("An earlier conversation")
  #expect(await eventually { prior.running })
  nav.run(merge)
  #expect(model.agent.busy && !prior.stopped)
  prior.text("The earlier reply")
  prior.end()
  #expect(await eventually { !model.agent.busy && prior.stopped })
  #expect(nav.escape())
  model.agent.connect = { _, _, _ in
    Issue.record("Opening the merge draft must not start an agent")
    throw AgentFailure("The draft was sent")
  }
  model.settingsCommand.agentBusy = { true }
  nav.commandDataChanged()
  #expect(
    nav.page?.blocks.flatMap(\.rows).first { $0.title == "Ask Agent to Merge" }?
      .subtitle == "Wait for the current agent turn")
  #expect(nav.results.first { $0.row.title == "Ask Agent to Merge" }?.row.actions.isEmpty == true)
  model.settingsCommand.agentBusy = { false }
  nav.commandDataChanged()
  nav.run(merge)
  let prompt = nav.input
  #expect(prompt.contains(try #require(location.localFolder).path) && prompt.contains(builtIn.path))
  #expect(prompt.contains("current built-in version") && prompt.contains("my saved settings and hotkeys"))
  #expect(prompt.contains("https://github.com/pietz/wicket/tree/window/v0.9.0/Sources/Extensions/window"))
  #expect(prompt.contains("Resolve shared-source symlinks from the tag"))
  #expect(prompt.contains("\" --diagnose extensions") && prompt.contains("activeFolder"))
  #expect(model.agent.active && model.agent.question.isEmpty && !model.agent.busy)
  #expect(nav.escape() && nav.showsSettings)

  _ = try extensionFolder(root, name: "window", fields: ["contract": 1])
  await host.reload()
  let mergeRepair = try #require(
    nav.results.first { $0.row.title == "Ask Agent to Merge" }?.row.actions.first)
  nav.run(mergeRepair)
  let repair = nav.input
  #expect(host.problems[id]?.usingBundled == true)
  #expect(
    repair.contains("two-way merge") && repair.contains("(contract 1)") && repair.contains("(contract 2)"))
  #expect(nav.escape() && nav.showsSettings)

  let remove = try #require(nav.results.first { $0.row.title == "Move to Trash" }?.row.actions.first)
  host.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
  nav.run(remove)
  #expect(nav.selectedTarget == "#cancel")
  #expect(
    nav.page?.confirmation?.body == "Wicket will use the built-in with your saved settings and hotkeys.")
  nav.run()
  #expect(nav.actionProblem == nil && host.locations[id]?.source == .brokenFallback)
  nav.run(remove)
  try confirmSettingsAction(in: nav)
  #expect(nav.actionProblem == CocoaError(.fileWriteNoPermission).localizedDescription)
  #expect(host.locations[id]?.source == .brokenFallback)
  let trash = root.appending(path: "Trashed extension")
  host.moveToTrash = { try files.moveItem(at: $0, to: trash) }
  let original = try Data(contentsOf: model.store.url)
  nav.run(remove)
  try confirmSettingsAction(in: nav)
  #expect(await eventually { host.locations[id]?.source == .bundled })
  #expect(host.commands[id]?.folder == builtIn)
  #expect(host.ownFolder(id) == nil)
  #expect(try String(contentsOf: trash.appending(path: "main.sh"), encoding: .utf8).contains("echo"))
  #expect(try Data(contentsOf: model.store.url) == original)
  await model.finish()
}

@MainActor @Test func onlyTheUsersOwnExtensionsGoToTheTrashIncludingBrokenOnes() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let trash = root.appending(path: "Trash")
  try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
  let host = ExtensionHost(folder: root, bundled: bundledExtensions)
  host.moveToTrash = {
    try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
  }
  _ = try extensionFolder(root, name: "echo")
  let broken = root.appending(path: "extensions/broken")
  try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
  try Data("{".utf8).write(to: broken.appending(path: "wicket.json"))
  await host.reload()
  #expect(host.problems["extension:broken"] != nil)
  #expect(host.ownFolder("extension:calculator") == nil)
  #expect(throws: ExtensionFailure.self) { try host.trash("extension:calculator") }
  for id in ["extension:echo", "extension:broken"] { try host.trash(id) }
  await host.reload()
  #expect(host.commands["extension:echo"] == nil && host.problems["extension:broken"] == nil)
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: trash.path).sorted() == ["broken", "echo"])
}

@MainActor @Test(arguments: [false, true])
func retiredCopiesCanBeTrashedWithoutMovingUnrelatedFiles(keepItems: Bool) async throws {
  let root = try scratch()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let extensions = root.appending(path: "extensions")
  let local = extensions.appending(path: "units")
  let userFile = local.appending(path: "notes.txt")
  let trash = root.appending(path: "Trash")
  try files.createDirectory(at: extensions, withIntermediateDirectories: true)
  try files.createDirectory(at: trash, withIntermediateDirectories: true)
  try files.copyItem(at: fixtureURL("retired-units"), to: local)
  let saved = try JSONEncoder().encode([
    "items": [Row(id: "marathon", title: "Marathon", actions: [.run(Address(input: "42.195 km in mi"))])]
  ])
  if keepItems {
    try saved.write(to: userFile)
    try Data().write(to: local.appending(path: ".DS_Store"))
  }
  let host = ExtensionHost(folder: root, bundled: bundledExtensions)
  let id = "extension:units"
  await host.reload()
  let builtIn = try #require(host.commands[id])
  #expect(builtIn.folder == host.locations[id]?.bundledFolder && host.problems[id] == nil)
  #expect(host.locations[id]?.shadowsBuiltIn == false)
  #expect(host.locations[id]?.localCopy?.retired == true)
  #expect(host.ownFolder(id).map { Edition.sameFolder($0, local) } == true)

  if keepItems {
    host.moveToTrash = { _ in throw CocoaError(.fileWriteNoPermission) }
    #expect(throws: CocoaError.self) { try host.trash(id) }
    #expect(
      Set(try files.contentsOfDirectory(atPath: local.path))
        == ["main.py", "notes.txt", "wicket.json", ".DS_Store"])
    #expect(try Data(contentsOf: userFile) == saved)
  }
  host.moveToTrash = {
    try files.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
  }
  try host.trash(id)
  await host.reload()
  #expect(host.ownFolder(id) == nil)
  #expect(host.commands[id] == builtIn && host.problems[id] == nil)
  let trashed = trash.appending(path: "units")
  #expect(Set(try files.contentsOfDirectory(atPath: trashed.path)) == ["main.py", "wicket.json"])
  if keepItems {
    #expect(Set(try files.contentsOfDirectory(atPath: local.path)) == ["notes.txt", ".DS_Store"])
    #expect(try Data(contentsOf: userFile) == saved)
  } else {
    #expect(!files.fileExists(atPath: local.path))
  }

}

@MainActor @Test func trashRefusesACopyThatChangedAfterTheUserConfirmed() async throws {
  let files = FileManager.default
  let root = try scratch()
  defer { try? files.removeItem(at: root) }
  let local = root.appending(path: "extensions/units")
  try files.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
  try files.copyItem(at: fixtureURL("retired-units"), to: local)
  let host = ExtensionHost(folder: root, bundled: bundledExtensions)
  let id = "extension:units"
  await host.reload()
  let confirmed = try #require(host.locations[id]?.localCopy)
  #expect(confirmed.retired)
  // Repaired into a valid override while the dialog was open.
  try files.removeItem(at: local)
  try files.copyItem(at: bundledExtensions.appending(path: "units"), to: local)
  await host.reload()
  host.moveToTrash = { _ in Issue.record("Nothing should move to the Trash") }
  #expect(throws: ExtensionFailure.self) { try host.trash(id, confirmed: confirmed) }
  #expect(files.fileExists(atPath: local.appending(path: "wicket.json").path))
}

@Test func anEditThatChangesNothingLeavesTheFileUntouched() throws {
  for json in [#"{ "transparency": 0.5 }"#, #"{ "blurRadius": 4 }"#] {
    try withSettings(json) { file in
      try file.bind(nil, to: HotkeyTarget(target: "extension:window", item: "left"))
      #expect(try String(contentsOf: file.url, encoding: .utf8) == json)
    }
  }
}

@Test func theCurvedSlidersOldValuesStayInTheFileButAreNotRead() throws {
  try withSettings(#"{"backgroundTransparency":0.75,"blur":4}"#) { file in
    #expect(try Configuration.load(at: file.url) == Configuration())
    try file.set("transparency", to: 0.5)
    let object = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
    #expect(object["backgroundTransparency"] == .number(0.75) && object["blur"] == .number(4))
    #expect(try Configuration.load(at: file.url).transparency == 0.5)
  }
}

@MainActor @Test func anUnreadableFileAtStartRunsNoExtensionUntilAValidOneLoads() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root, bundled: bundledExtensions)
  await model.extensions.reload()
  // The file may switch the calculator off, but it no longer reads: the defaults must not switch it on.
  try Data(#"{"providers":[{"id":"extension:calculator","enabled":false}],"#.utf8)
    .write(to: model.store.url)
  model.store.start(watching: false)
  #expect(model.problem?.hasPrefix("Config:") == true)
  model.navigator.input = "2+2"
  await model.navigator.settled()
  #expect(!model.navigator.results.contains { $0.provider == "extension:calculator" })
  model.navigator.input = "3+3"
  await model.navigator.settled()
  #expect(!model.navigator.results.contains { $0.provider == "extension:calculator" })
  // Once a valid file loads, it decides, and what is shown follows it without another keystroke.
  try Data("{}".utf8).write(to: model.store.url)
  model.store.load()
  await model.navigator.settled()
  #expect(model.navigator.results.map(\.provider) == ["extension:calculator"])
  await model.finish()
}

@MainActor @Test func aSymlinkedConfigIsEditedAndWatchedWhereItPoints() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let target = root.appending(path: "dotfiles/wicket.json")
  try FileManager.default.createDirectory(
    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("{}".utf8).write(to: target)
  let link = root.appending(path: "config/config.json")
  try FileManager.default.createDirectory(
    at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
  let store = ConfigurationStore(url: link)
  store.start()
  #expect(store.change { try $0.set("textSize", to: "large") })
  #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
  #expect(try Configuration.load(at: target).textSize == .large && store.configuration.textSize == .large)
  // An edit where the link points reloads, once the events of the setup have passed.
  try await Task.sleep(for: .milliseconds(500))
  try Data(#"{"textSize":"small"}"#.utf8).write(to: target, options: .atomic)
  #expect(await eventually { store.configuration.textSize == .small })
}

@Test func settingsReapplyAnEditWhenTheFileChangesDuringTheSave() throws {
  try withSettings(#"{"extensions":{"window":{"gap":"0"}}}"#) { file in
    var attempts = 0
    let configuration = try file.edit { object in
      var extensions = object["extensions"] as? [String: [String: String]] ?? [:]
      extensions["window", default: [:]]["gap"] = "8"
      object["extensions"] = extensions
      attempts += 1
      if attempts == 1 {
        let external = #"{"extensions":{"window":{"gap":"0","almostMaximize":"80"}},"future":true}"#
        try Data(external.utf8).write(to: file.url, options: .atomic)
      }
    }
    #expect(attempts == 2)
    #expect(
      configuration.extensions["window"] == .object(["gap": .string("8"), "almostMaximize": .string("80")]))
    let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file.url))
    #expect(json["future"] == .bool(true))
  }
}

@Test func overlappingSettingsSavesUseTheSameLockThroughASymlink() throws {
  try withSettings { file in
    let alias = file.url.deletingLastPathComponent().appending(path: "alias.json")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file.url)
    let firstEditing = DispatchSemaphore(value: 0)
    let releaseFirst = DispatchSemaphore(value: 0)
    let secondCalling = DispatchSemaphore(value: 0)
    let secondEditing = DispatchSemaphore(value: 0)
    let saves = DispatchGroup()
    defer {
      releaseFirst.signal()
      _ = saves.wait(timeout: .now() + .seconds(5))
    }
    DispatchQueue.global().async(group: saves) {
      do {
        try file.edit { object in
          firstEditing.signal()
          guard releaseFirst.wait(timeout: .now() + .seconds(5)) == .success else {
            throw CocoaError(.fileWriteUnknown)
          }
          object["resultsOnlyWhenTyping"] = true
        }
      } catch { Issue.record(error) }
    }
    try #require(firstEditing.wait(timeout: .now() + .seconds(5)) == .success)
    DispatchQueue.global().async(group: saves) {
      do {
        secondCalling.signal()
        try ConfigurationFile(url: alias).edit { object in
          secondEditing.signal()
          #expect(object["resultsOnlyWhenTyping"] as? Bool == true)
          object["transparency"] = 0.75
        }
      } catch { Issue.record(error) }
    }
    try #require(secondCalling.wait(timeout: .now() + .seconds(5)) == .success)
    #expect(secondEditing.wait(timeout: .now() + .milliseconds(100)) == .timedOut)
    releaseFirst.signal()
    try #require(saves.wait(timeout: .now() + .seconds(5)) == .success)
    let updated = try Configuration.load(at: file.url)
    #expect(updated.resultsOnlyWhenTyping && updated.transparency == 0.75)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == file.url.path)
  }
}

@MainActor @Test func panelSettingsNavigateFilterAndWriteThroughConfigurationStore() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: bundledExtensions)
  model.settingsCommand.loginStatus = { .notRegistered }
  var initial = Configuration()
  initial.transparency = 0.65
  initial.blurRadius = 3.7
  try initial.save(at: model.store.url)
  model.store.load()
  _ = try extensionFolder(folder, name: "apps", fields: ["name": "Local Apps"])
  await model.extensions.reload()
  let surface = RecordingSurface()
  let navigator = model.navigator
  navigator.surface = surface

  navigator.go(try #require(Address(url: URL(string: "wicket://settings")!)))
  navigator.input = "transparency"
  #expect(navigator.results.first?.row.title == "Transparency")
  let searchTurn = navigator.pageTurn
  let searchSelection = navigator.selection
  navigator.run()
  #expect(navigator.viewTitle == "Appearance" && navigator.input.isEmpty)
  #expect(navigator.selectedTarget == "#field:transparency")

  let file = model.store.url
  let before = try Data(contentsOf: file)
  let turn = navigator.pageTurn
  let transparency = try #require(navigator.page?.fields["transparency"])
  let blur = try #require(navigator.page?.fields["blurRadius"])
  #expect(!transparency.isText && transparency.value == "0.65")
  #expect(transparency.sliderLabel("0.3") == "30%")
  #expect(!blur.isText && blur.value == "3.7" && blur.sliderLabel(blur.value) == "3.7")
  #expect(navigator.stepField(1))
  #expect(surface.presentation.surfaceStyle?.transparency == 0.7)
  #expect(surface.presentation.surfaceStyle?.blurRadius == 3.7)
  #expect(model.store.configuration.transparency == 0.65)
  #expect(try Data(contentsOf: file) == before)
  #expect(await eventually { model.store.configuration.transparency == 0.7 })
  #expect(surface.presentation.surfaceStyle == nil)
  navigator.changeField(.init(name: "transparency", value: "0.8", phase: .commit), turn: turn)
  #expect(surface.presentation.surfaceStyle == nil)
  #expect(try Configuration.load(at: file).transparency == 0.8)
  navigator.changeField(.init(name: "transparency", value: "0.9", phase: .preview), turn: turn)
  #expect(navigator.escape())
  #expect(navigator.viewTitle == "Settings" && surface.presentation.surfaceStyle == nil)
  #expect(navigator.input == "transparency" && navigator.selection == searchSelection)
  #expect(navigator.pageTurn == searchTurn)
  #expect(navigator.escape() && navigator.input.isEmpty)
  #expect(try Configuration.load(at: file).transparency == 0.8)

  let extensions = try #require(navigator.results.first { $0.row.title == "Extensions" })
  navigator.runRow(extensions)
  navigator.input = "windows"
  let windows = try #require(navigator.results.first { $0.row.title == "Windows" })
  let disable = try #require(windows.row.actions.last)
  navigator.runRow(windows, action: disable)
  #expect(navigator.results.first?.row.subtitle?.hasPrefix("Off") == true)
  #expect(navigator.input == "windows")
  navigator.run()
  #expect(
    navigator.viewTitle == "Extensions › Windows" && navigator.page?.fields["enabled"]?.value == "false")
  let extensionTurn = navigator.pageTurn
  navigator.changeField(.init(name: "enabled", value: "true", phase: .commit), turn: extensionTurn)
  #expect(model.store.configuration.isEnabled("extension:window", extensions: model.extensions.ids))
  let gap = try #require(navigator.page?.textFields.first)
  navigator.focusPageText(gap.name, turn: extensionTurn)
  navigator.editPageText(gap.name, to: "15.5", turn: extensionTurn)
  navigator.run()
  #expect(try Configuration.load(at: file).extensions["window"]?["gap"].string == "15.5")

  try ConfigurationFile(url: file).set("gap", to: "8", forExtension: "window")
  model.store.load()
  #expect(navigator.page?.fields[gap.name]?.value == "8")
  #expect(navigator.escape() && navigator.viewTitle == "Extensions")
  #expect(navigator.input == "windows" && navigator.selection == windows.id)
  #expect(navigator.escape() && navigator.viewTitle == "Extensions" && navigator.input.isEmpty)
  #expect(navigator.escape() && navigator.viewTitle == "Settings")
  #expect(navigator.selection == extensions.id)

  navigator.go(try #require(Address(url: URL(string: "wicket://settings?input=extensions/window")!)))
  #expect(navigator.viewTitle == "Extensions › Windows" && navigator.input.isEmpty)
  #expect(navigator.escape() && navigator.command == nil)
  navigator.go(SettingsCommand.extensionAddress("extension:apps"))
  #expect(navigator.viewTitle == "Extensions › Local Apps")
  navigator.go(SettingsCommand.extensionAddress("apps"))
  #expect(navigator.viewTitle == "Extensions › Apps")
  await model.finish()
}

@MainActor @Test func panelSettingsKeepAnEditWithItsManifestKeyAcrossReloads() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  try Configuration().save(at: model.store.url)
  model.store.load()
  let port = ["name": "port", "type": "text", "description": "Port"]
  let host = ["name": "host", "type": "text", "description": "Host"]
  func install(_ settings: [[String: String]]) async throws {
    _ = try extensionFolder(folder, fields: ["settings": settings])
    await model.extensions.reload()
  }
  try await install([port])
  let navigator = model.navigator
  navigator.go(SettingsCommand.extensionAddress("extension:test"))
  let key = try #require(navigator.page?.textFields.first?.name)
  let turn = navigator.pageTurn
  navigator.focusPageText(key, turn: turn)
  navigator.editPageText(key, to: "8080", turn: turn)
  try await install([host, port])
  #expect(navigator.pageTurn == turn && navigator.focusedPageField == key)
  navigator.run()
  let saved = try Configuration.load(at: model.store.url).extensions["test"]
  #expect(saved?["port"].string == "8080" && saved?["host"].string == nil)

  navigator.focusPageText(key, turn: turn)
  navigator.editPageText(key, to: "9090", turn: turn)
  try await install([host])
  #expect(navigator.focusedPageField == nil)
  navigator.blurPageText(key, turn: turn)
  #expect(try Configuration.load(at: model.store.url).extensions["test"] == saved)
  await model.finish()
}

@MainActor @Test func panelSettingsShowFractionalDefaultsAndCanUnsetAChoice() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  try Configuration().save(at: model.store.url)
  model.store.load()
  _ = try extensionFolder(
    folder,
    fields: [
      "settings": [
        [
          "name": "fraction", "type": "number", "description": "Fraction", "min": 0, "max": 10,
          "default": 1.25,
        ],
        ["name": "mode", "type": "choice", "description": "Mode", "options": ["a", "b"]],
      ]
    ])
  await model.extensions.reload()
  let navigator = model.navigator
  navigator.go(SettingsCommand.extensionAddress("extension:test"))
  let fields = try #require(navigator.page?.fields)
  let fraction = try #require(fields.values.first { $0.label == "Fraction" })
  #expect(fraction.value == "1.25")
  let mode = try #require(fields.values.first { $0.label == "Mode" })
  #expect(mode.control == .choice([.init("", label: "Unset"), .init("a"), .init("b")]))
  #expect(mode.value == "")
  navigator.select(try #require(navigator.results.first { $0.row.id == mode.id }).id)
  navigator.run()
  #expect(try Configuration.load(at: model.store.url).extensions["test"]?["mode"].string == "a")
  #expect(navigator.stepField(-1))
  #expect(navigator.page?.fields[mode.name]?.value == "")
  #expect(try Configuration.load(at: model.store.url).extensions["test"]?["mode"].string == nil)
  await model.finish()
}

@MainActor @Test func panelSettingsRepairShowsFailedRegistrationForAnAvailableTarget() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.loginStatus = { .notRegistered }
  let target = HotkeyTarget(target: "settings")
  let shortcut = try Shortcut("ctrl+option+s")
  var config = Configuration()
  config.hotkeys = [.init(keys: shortcut, target: target)]
  try config.save(at: model.store.url)
  model.store.load()
  model.store.bindingProblem = "Shortcut is in use."
  model.store.bindingFailures[target] = .init(
    shortcut: shortcut.description, resolution: .registrationFailed, problem: "Shortcut is in use.")
  let navigator = model.navigator
  navigator.go(SettingsCommand.address(""))
  let repair = try #require(navigator.results.first { $0.row.title == "Hotkey needs attention" })
  navigator.runRow(repair)
  let failed = try #require(navigator.results.first { $0.row.title == "Settings" })
  #expect(failed.row.subtitle == "Shortcut is in use.")
  #expect(failed.row.actions.map(\.kind) == [.hotkey(target, record: true), .hotkey(target, record: false)])
  navigator.select(failed.id)
  #expect(navigator.presentation.returnLabel == "Record")
  await model.finish()
}

@MainActor @Test func panelVoiceSettingsReadPermissionAndWriteWithoutListening() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: nil)
  try Configuration().save(at: model.store.url)
  model.store.load()
  model.settingsCommand.microphoneStatus = { .notDetermined }
  let navigator = model.navigator
  let controller = PaletteController(
    model: model, drawsGlass: false, panel: RoutingPanel(),
    transcriber: {
      Issue.record("Opening Settings must not make a transcriber")
      return FakeTranscriber()
    })
  controller.show(orderFront: false) {
    navigator.go(SettingsCommand.address(""))
  }
  #expect(controller.input.voice == nil)

  let surface = RecordingSurface()
  navigator.surface = surface
  navigator.input = "microphone permission"
  #expect(navigator.results.first?.row.title == "Microphone Permission")
  navigator.run()
  #expect(navigator.viewTitle == "Voice")
  #expect(navigator.selectedTarget == "#row:microphone-permission")
  #expect(
    navigator.page?.blocks.flatMap(\.rows).first { $0.title == "Permission" }?.value == "Not requested yet")
  #expect(navigator.page?.fields["listenOnOpen"]?.value == "true")
  let turn = navigator.pageTurn
  navigator.changeField(.init(name: "listenOnOpen", value: "false", phase: .commit), turn: turn)
  #expect(try !Configuration.load(at: model.store.url).voice.listenOnOpen)
  #expect(controller.input.voice == nil)

  let privacy = try #require(navigator.results.first { $0.row.title == "Open Microphone Settings" })
  navigator.runRow(privacy)
  let url = try #require(
    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"))
  #expect(surface.effects == [.run(.open(url), from: privacy)])
  #expect(navigator.escape() && navigator.viewTitle == "Settings")
  await model.finish()
}

@MainActor @Test func panelAgentSettingsRefreshOptionsAndPreserveAgentSpecificDefaults() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: nil)
  var initial = Configuration()
  initial.agent.model = "saved-model"
  initial.agent.effort = "xhigh"
  initial.agent.speed = "on"
  try initial.save(at: model.store.url)
  model.store.load()
  model.settingsCommand.agentInstalled = { $0 == .claude }
  model.store.checkSignIn = { $0 == .claude ? .signedOut : .unknown }
  model.store.discover = {
    $0 == .claude ? [.init(id: "sonnet", name: "Sonnet", efforts: ["low", "high"])] : []
  }
  let navigator = model.navigator
  navigator.go(SettingsCommand.address(""))
  navigator.input = "reasoning effort"
  #expect(navigator.results.first?.row.title == "Reasoning effort")
  navigator.run()
  #expect(navigator.viewTitle == "Agent")
  await model.store.discovery?.value

  let modelField = try #require(navigator.page?.fields["model"])
  #expect(modelField.value == "saved-model")
  #expect(
    modelField.control
      == .choice([
        .init("fable", label: "Fable (unavailable)", enabled: false),
        .init("opus", label: "Opus (unavailable)", enabled: false), .init("sonnet", label: "Sonnet"),
        .init("haiku", label: "Haiku (unavailable)", enabled: false),
        .init("saved-model", label: "Saved: saved-model", enabled: false),
      ]))
  #expect(
    navigator.page?.blocks.flatMap(\.rows).first { $0.target == "#row:cli-sign-in" }?
      .subtitle?.contains("claude auth login") == true)
  #expect(navigator.page?.fields["speed"]?.value == "on")
  #expect(navigator.page?.fields["effort"]?.value == "xhigh")
  #expect(navigator.page?.fields["effort"]?.steppedValue() == "low")
  #expect(navigator.page?.fields["model"]?.steppedValue(-1, wrapping: false) == "sonnet")

  func set(_ name: String, _ value: String) {
    navigator.changeField(.init(name: name, value: value, phase: .commit), turn: navigator.pageTurn)
  }
  set("model", "opus")
  #expect(model.configuration.agent.model == "saved-model")
  set("model", "sonnet")
  #expect(try Configuration.load(at: model.store.url).agent.model == "sonnet")
  // Unsaved choices show what a turn uses, never an empty "Default".
  #expect(navigator.page?.fields["mode"]?.value == "auto")
  set("mode", "acceptEdits")
  set("effort", "high")
  set("streamAnswers", "false")
  let retention = try #require(navigator.page?.fields["answerRetention"])
  #expect(retention.sliderLabel(retention.value) == "1 min")
  navigator.select(navigator.results.first { $0.row.id == retention.id }?.id)
  #expect(navigator.stepField(1))
  #expect(navigator.page?.fields["answerRetention"]?.sliderLabel("4") == "5 min")
  #expect(try Configuration.load(at: model.store.url).agent.answerRetention == .fiveMinutes)
  #expect(model.configuration.agent.model == "sonnet" && model.configuration.agent.mode == "acceptEdits")
  #expect(model.configuration.agent.effort == "high")

  set("agent", "codex")
  let saved = try Configuration.load(at: model.store.url).agent
  #expect(saved.agent == .codex && saved.model == nil && saved.mode == nil)
  #expect(saved.effort == nil && saved.speed == nil)
  #expect(!saved.streamAnswers && saved.answerRetention == .fiveMinutes)
  #expect(navigator.page?.fields["speed"] == nil)
  #expect(
    navigator.page?.blocks.flatMap(\.rows).first { $0.target == "#row:cli-sign-in" }?
      .subtitle?.contains("codex login") == true)
  await model.finish()
}

@MainActor @Test func panelClearAgentHistoryRequiresConfirmation() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let historyFile = folder.appending(path: "agent-history.json")
  let runs = AgentHistory(url: historyFile)
  runs.save(.init(id: "fixture", agent: .claude, session: nil, used: Date(), source: nil, turns: []))
  let model = LauncherModel(
    agentHistory: runs, history: UsageHistory(url: folder.appending(path: "usage.json")),
    folder: folder, bundled: nil)
  model.store.discover = { _ in [] }
  model.store.checkSignIn = { _ in .unknown }
  model.settingsCommand.agentInstalled = { _ in false }
  let navigator = model.navigator
  navigator.go(SettingsCommand.address("agent"))
  await model.store.discovery?.value
  let clear = try #require(navigator.results.first { $0.row.title == "Clear History…" })
  #expect(navigator.page?.blocks.flatMap(\.rows).first { $0.title == "Saved runs" }?.value == "1")
  navigator.runRow(clear)
  #expect(navigator.presentation.hidesSearch)
  #expect(navigator.results.map(\.row.title) == ["Cancel", "Clear History"])
  #expect(clear.row.tone == .destructive)
  #expect(navigator.results.last?.row.actions.first?.tone == .destructive)
  #expect(navigator.selectedTarget == ConfirmationContent.target(false))
  let cancelled = navigator.pageTurn
  navigator.run()
  #expect(runs.runs.count == 1 && navigator.viewTitle == "Agent" && navigator.selection == clear.id)

  navigator.runRow(clear)
  #expect(!navigator.clickTarget(ConfirmationContent.target(true), revision: cancelled))
  navigator.move(1)
  #expect(navigator.presentation.returnLabel == "Clear History")
  #expect(navigator.escape() && runs.runs.count == 1 && navigator.selection == clear.id)

  navigator.runRow(clear)
  #expect(navigator.clickTarget(ConfirmationContent.target(true), revision: navigator.pageTurn))
  #expect(runs.runs.isEmpty && navigator.viewTitle == "Agent")
  #expect(navigator.page?.blocks.flatMap(\.rows).first { $0.title == "Saved runs" }?.value == "0")
  #expect(!navigator.results.contains { $0.row.title == "Clear History…" })
  await model.finish()
  #expect(AgentHistory(url: historyFile).runs.isEmpty)
}

@MainActor @Test func panelSettingsRootMatchesAreExactAndRestoreTheRootSearch() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: nil)
  model.store.discover = { _ in [] }
  model.store.checkSignIn = { _ in .unknown }
  let navigator = model.navigator
  for query in ["ext", "extensions"] {
    navigator.input = query
    #expect(navigator.selected?.row.title == "Extensions")
    navigator.run()
    #expect(navigator.viewTitle == "Extensions")
    #expect(navigator.escape() && navigator.input == query)
  }
  navigator.input = "blu"
  #expect(!navigator.results.contains { $0.provider == "settings" && $0.row.title == "Blur" })
  navigator.input = "blur"
  let blur = try #require(navigator.results.first { $0.provider == "settings" && $0.row.title == "Blur" })
  #expect(navigator.selected == blur && !navigator.awaitsPattern)
  navigator.run()
  #expect(navigator.viewTitle == "Appearance" && navigator.selectedTarget == "#field:blurRadius")
  #expect(navigator.escape() && navigator.command == nil)
  #expect(navigator.input == "blur" && navigator.selection == blur.id)

  navigator.input = "model"
  #expect(navigator.selected?.row.title == "Model")
  navigator.run()
  #expect(navigator.viewTitle == "Agent" && navigator.selectedTarget == "#field:model")
  #expect(navigator.escape())
  navigator.input = "preferences blur"
  #expect(navigator.selected?.keywordArgument?.text == "blur")
  navigator.run()
  #expect(navigator.input == "blur" && navigator.results.first?.row.title == "Blur")
  #expect(navigator.escape() && navigator.input == "preferences blur")
  await model.finish()
}

@MainActor @Test func panelSettingsSectionFilterFindsItsOwnTargetsAndRestoresItsParent() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: bundledExtensions)
  model.settingsCommand.loginStatus = { .notRegistered }
  await model.extensions.reload()
  let navigator = model.navigator
  navigator.go(SettingsCommand.address("general", focus: "row:config-folder"))
  let generalTurn = navigator.pageTurn
  #expect(navigator.selectedTarget == "#row:config-folder")
  navigator.input = "blur"
  #expect(navigator.results.map(\.row.title) == ["Ask agent"])
  navigator.input = "launch at login"
  let login = try #require(navigator.selected)
  #expect(login.row.title == "Launch at Login")
  let filterTurn = navigator.pageTurn
  navigator.run()
  #expect(navigator.viewTitle == "General" && navigator.selectedTarget == "#field:launchAtLogin")
  #expect(navigator.escape() && navigator.pageTurn == filterTurn && navigator.selection == login.id)
  #expect(navigator.input == "launch at login")
  #expect(navigator.escape() && navigator.pageTurn == generalTurn)
  #expect(navigator.selectedTarget == "#row:config-folder" && navigator.input.isEmpty)
  navigator.input = "login"
  navigator.input = ""
  #expect(navigator.pageTurn == generalTurn && navigator.selectedTarget == "#row:config-folder")

  navigator.go(SettingsCommand.address(""))
  navigator.input = "saved moves"
  #expect(navigator.results.first?.row.title == "Saved Moves")
  navigator.run()
  #expect(navigator.viewTitle == "Extensions › Windows")
  #expect(navigator.selected?.row.title == "Add Window Move")
  navigator.input = "enabled"
  #expect(navigator.results.map(\.row.title) == ["Enabled"])
  navigator.run()
  #expect(navigator.selectedTarget == "#field:enabled")
  await model.finish()
}

@MainActor @Test func escapeRightAfterAnArrowStepSavesTheStep() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: nil)
  try Configuration().save(at: model.store.url)
  model.store.load()
  let navigator = model.navigator
  let before = model.store.configuration.blurRadius
  navigator.input = "blur"
  navigator.run()
  #expect(navigator.selectedTarget == "#field:blurRadius")
  // Escape lands inside the step's commit delay.
  #expect(navigator.stepField(1))
  #expect(navigator.escape() && navigator.command == nil)
  #expect(try Configuration.load(at: model.store.url).blurRadius == before + 0.5)
  await model.finish()
}

@MainActor @Test func aSettingsListLinkOpensItsPanelAndFocusesAnEntry() async throws {
  let folder = try scratch()
  defer { removeHeadlessScratch(folder) }
  let model = LauncherModel.testing(in: folder, bundled: bundledExtensions)
  model.store.start(watching: false)
  #expect(
    model.store.change {
      try $0.set(
        "links-search", to: ["links": [["id": "example", "title": "Example", "url": "https://example.com"]]],
        in: "extensions")
    })
  await model.extensions.reload()
  let nav = model.navigator
  let moves = try #require(URL(string: "wicket://settings?input=window/moves"))
  nav.go(try #require(Address(url: moves)))
  #expect(nav.viewTitle == "Extensions › Windows" && nav.selected?.row.title == "Add Window Move")
  let link = try #require(URL(string: "wicket://settings?input=links-search/links&focus=item:example"))
  nav.go(try #require(Address(url: link)))
  #expect(nav.viewTitle == "Extensions › Quicklinks")
  #expect(nav.selectedTarget == "#row:setting-links/example")
  #expect(nav.escape() && nav.command == nil)

  nav.go(SettingsCommand.address(""))
  nav.input = "example"
  #expect(nav.selected?.row.title == "Example")
  nav.run()
  #expect(nav.viewTitle == "Extensions › Quicklinks" && nav.selectedTarget == "#row:setting-links/example")
  nav.input = "example"
  #expect(nav.selected?.row.title == "Example")
  nav.run()
  #expect(nav.selectedTarget == "#row:setting-links/example")
  await model.finish()
}

@MainActor func confirmSettingsAction(in nav: Navigator) throws {
  let row = try #require(nav.results.first { $0.row.id == "#confirm" })
  nav.select(row.id)
  nav.run()
}

@MainActor @Test func panelClipboardSettingsShowUsageAndConfirmClear() async throws {
  let folder = try scratch()
  defer { removeHeadlessScratch(folder) }
  let clipboard = ClipboardHistory(
    url: folder.appending(path: "private/clipboard-history.json"), pasteboard: FakePasteboard(), interval: nil
  )
  clipboard.capture("First")
  let model = LauncherModel(
    clipboard: clipboard, history: UsageHistory(url: folder.appending(path: "usage.json")),
    folder: folder, bundled: nil)
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.address("extensions/clipboard", focus: "row:clear-clipboard"))
  #expect(nav.selected?.row.title == "Clear Clipboard History")
  #expect(nav.page?.blocks.flatMap(\.rows).contains { $0.title == "Image storage" } == true)
  clipboard.capture("Second")
  #expect(nav.page?.blocks.flatMap(\.rows).first { $0.title == "Saved clips" }?.value == "2")
  nav.run()
  #expect(nav.selectedTarget == "#cancel" && nav.page?.confirmation?.destructive == true)
  nav.run()
  #expect(clipboard.clips.count == 2)
  nav.run()
  try confirmSettingsAction(in: nav)
  #expect(clipboard.clips.isEmpty)
  #expect(nav.page?.blocks.flatMap(\.rows).first { $0.title == "Saved clips" }?.value == "0")
  #expect(nav.results.first { $0.row.title == "Clear Clipboard History" }?.row.actions.isEmpty == true)
  await model.finish()
}

@MainActor @Test func aSettingsLinkOrHotkeyDuringARunningAnswerKeepsTheAnswer() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, bundled: nil)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  let fake = FakeAgent()
  model.agent.connect = { _, _, _ in fake }
  model.navigator.input = "Plan my day"
  model.navigator.send()
  #expect(await eventually { fake.running })
  let link = try #require(Address(url: URL(string: "wicket://settings?input=agent&focus=field:model")!))
  model.navigator.open(link)
  await model.navigator.settled()
  #expect(model.navigator.answering && model.navigator.command == nil && fake.cancels == 0)
  #expect(model.navigator.actionProblem?.contains("still answering") == true)
  fake.end()
  #expect(await eventually { !model.agent.busy })
  model.navigator.open(link)
  await model.navigator.settled()
  #expect(model.navigator.viewTitle == "Agent")
  await model.finish()
}
