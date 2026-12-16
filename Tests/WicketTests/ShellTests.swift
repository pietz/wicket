import Darwin
import Foundation
import Testing

@testable import WicketApp
@testable import shell

private func request(
  _ input: String, submitted: Bool = false, action: String = "", terminal: String? = nil,
  command: String? = nil
) -> JSON {
  var request: [String: JSON] = [
    "input": .string(input), "event": .string(submitted ? "action" : "view"), "action": .string(action),
  ]
  if let terminal { request["settings"] = .object(["terminal": .string(terminal)]) }
  if let command { request["fields"] = .object(["command": .string(command)]) }
  return .object(request)
}

@Test func onlyAChosenCommandIsHandedToTheTerminal() throws {
  // A temporary folder whose name is not ASCII, as a user's can be.
  let temporary = try scratch().appending(path: "café ü")
  try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
  var opened: [String] = []
  let open = { (words: [String]) in
    opened.append(words.last ?? "")
    return true
  }
  func answered(_ input: String, submitted: Bool = false, action: String = "") -> String {
    answer(request(input, submitted: submitted, action: action), temporary: temporary.path, open: open)
  }
  // Typing, the root and links describe the command; Return on the row runs it with its input.
  let described = try JSONDecoder().decode(ProviderView.self, from: Data(answered("> git status").utf8))
  let row = try #require(described.items.first)
  #expect(row.title == "git status" && row.subtitle == "Open in Terminal")
  #expect(
    row.actions.map(\.kind) == [
      .run(Address(fields: ["command": "git status"], action: "open-terminal", background: true)),
      .run(Address(fields: ["command": "git status"], action: "run-in-wicket", push: true)),
    ])
  // Nothing typed is a hint; chosen with nothing typed it still runs nothing.
  #expect(answered(">").contains("Type a command after >") && opened.isEmpty)
  #expect(!answered("echo hi", submitted: true).isEmpty && opened.isEmpty)
  #expect(!answered("echo hi", action: "open-terminal").isEmpty && opened.isEmpty)
  // Chosen: written as the user's own executable file and opened, with nothing to show.
  #expect(answered("echo hi", submitted: true, action: "open-terminal").isEmpty)
  let file = try #require(opened.first)
  #expect(file.hasPrefix(temporary.path + "/wicket-shell-") && file.hasSuffix(".command"))
  let permissions = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
  #expect(permissions == 0o700)
  #expect(try String(contentsOfFile: file, encoding: .utf8).contains("-c 'echo hi'"))
  // Each hand-over is a new file, and one the terminal could not open is removed; the panel stays.
  #expect(answered("pwd", submitted: true, action: "open-terminal").isEmpty && Set(opened).count == 2)
  let refused = answer(request("ls", submitted: true, action: "open-terminal"), temporary: temporary.path) {
    _ in false
  }
  #expect(refused.contains("Could not open the terminal"))
  #expect(try JSONDecoder().decode(ProviderView.self, from: Data(refused.utf8)).diagnostic == .launch)
  #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path).count == 2)
}

@Test func shellKeepsRedirectionInThePreviewAndTheCommandFile() throws {
  let directory = try scratch()
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = "> > notes.txt printf hello"
  let preview = answer(request(input))
  let view = try JSONDecoder().decode(ProviderView.self, from: Data(preview.utf8))
  let row = try #require(view.items.first)
  guard case .run(let action)? = row.actions.first?.kind else {
    Issue.record("Expected a Shell action")
    return
  }
  let command = try #require(action.fields?["command"])
  #expect(row.title == "> notes.txt printf hello" && command == row.title)
  var opened: String?
  let response = answer(
    request("", submitted: true, action: "open-terminal", command: command), temporary: directory.path
  ) { words in
    opened = words.last
    return true
  }
  #expect(response.isEmpty)
  let script = try String(contentsOfFile: #require(opened), encoding: .utf8)
  #expect(script.contains("-c '> notes.txt printf hello'"))
}

@Test func shellHandsTheFileToItsChosenTerminal() throws {
  let manifest = try official("shell").manifest
  guard case .field(let field) = try #require(manifest.settings.first) else {
    Issue.record("Expected a terminal setting")
    return
  }
  let options = try #require(field.options)
  #expect(field.name == "terminal" && field.default == "default")
  #expect(options.map(\.label) == ["System default", "Terminal", "iTerm2", "Ghostty"])
  #expect(
    options.map(\.requiresApp) == [
      nil, "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
    ])
  #expect(field.availableOptions { _ in false }.map(\.value) == ["default"])
  #expect(
    field.availableOptions { ["com.apple.Terminal", "com.mitchellh.ghostty"].contains($0) }.map(\.value)
      == ["default", "com.apple.Terminal", "com.mitchellh.ghostty"])
  guard case .field(let destination) = try #require(manifest.settings.first { $0.name == "runIn" }) else {
    Issue.record("Expected a run destination setting")
    return
  }
  #expect(destination.default == "terminal" && destination.options?.map(\.value) == ["terminal", "wicket"])

  let directory = try scratch()
  defer { try? FileManager.default.removeItem(at: directory) }
  for option in options {
    var calls: [[String]] = []
    let output = answer(
      request("echo hi", submitted: true, action: "open-terminal", terminal: option.value),
      temporary: directory.path
    ) { words in
      calls.append(words)
      return true
    }
    let file = try #require(calls.first?.last)
    let arguments = option.requiresApp.map { ["-b", $0] } ?? []
    #expect(calls == [["/usr/bin/open"] + arguments + [file]])
    #expect(output.isEmpty)
  }
}

@Test func shellFallsBackToTheSystemHandlerWhenItsTerminalCannotOpen() throws {
  let directory = try scratch()
  defer { try? FileManager.default.removeItem(at: directory) }
  var calls: [[String]] = []
  let output = answer(
    request("echo hi", submitted: true, action: "open-terminal", terminal: "com.mitchellh.ghostty"),
    temporary: directory.path
  ) { words in
    calls.append(words)
    return calls.count == 2
  }
  let file = try #require(calls.first?.last)
  #expect(calls == [["/usr/bin/open", "-b", "com.mitchellh.ghostty", file], ["/usr/bin/open", file]])
  #expect(output.isEmpty)
  #expect(FileManager.default.fileExists(atPath: file))
}

@Test func theTerminalFileRunsTheCommandInTheFolderThenStaysThere() throws {
  #expect(
    terminalScript("echo 'hi'", folder: "/Users/me/it's", shell: "/bin/zsh")
      == #"""
      #!/bin/sh
      cd '/Users/me/it'\''s' || exit 1
      '/bin/zsh' -l -i -o NO_HUP -c 'echo '\''hi'\'''
      exec '/bin/zsh' -l

      """#)
  // Run as the terminal would run it, here without a terminal.
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "it's")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let file = try #require(
    writeCommandFile(terminalScript("pwd > out; exit", folder: folder.path, shell: "/bin/sh"), in: root.path))
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/bin/sh")
  process.arguments = [file]
  // The command's shell is interactive and reads startup files: none of the developer's.
  process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
  process.standardInput = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  #expect(try String(contentsOf: folder.appending(path: "out"), encoding: .utf8) == folder.path + "\n")
}

@Test func aHandOverSweepsTheTerminalFilesOfEarlierOnes() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  for name in ["wicket-shell-1.command", "wicket-shell-2.command", "other.command"] {
    try Data().write(to: root.appending(path: name))
  }
  for name in ["wicket-shell-1.command", "other.command"] {
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: root.appending(path: name).path)
  }
  sweep(root.path)
  // The old one goes; one the terminal may still be opening and anything else stay.
  let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
  #expect(left == ["other.command", "wicket-shell-2.command"])
}

private func installShell(in root: URL) throws {
  let temporary = root.appending(path: "tmp")
  try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
  let folder = root.appending(path: "extensions/shell")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  var manifest =
    try JSONSerialization.jsonObject(
      with: Data(contentsOf: officialExtensions.appending(path: "shell/wicket.json"))) as! [String: Any]
  manifest["command"] = [
    "/usr/bin/env", "-u", "TERM", "TMPDIR=" + temporary.path, "HOME=" + root.path, "SHELL=/bin/sh",
    "PYTHONDONTWRITEBYTECODE=1", officialExtensions.appending(path: "shell/main").path,
  ]
  try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appending(path: "wicket.json"))
}

@MainActor @Test(arguments: [">", "> echo old"])
func shellFastReturnKeepsTheTerminalDestination(_ initial: String) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  // Ask the real extension for previews, but record actions without opening a terminal.
  let folder = try extensionFolder(
    root, name: "shell",
    script: #"""
      IFS= read -r request
      case "$request" in
        *'"event":"match"'*) printf '%s\n' "$request" | "$1" ;;
        *) printf '%s\n' "$request" >> log.jsonl; echo '{}' ;;
      esac
      """#,
    fields: [
      "match": "^>",
      "command": ["/bin/sh", "main.sh", officialExtensions.appending(path: "shell/main").path],
    ])
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  await model.extensions.reload()
  nav.input = initial
  await nav.settled()
  if initial == ">" {
    #expect(nav.selected?.row.title == "Type a command after >" && nav.returnAction == nil)
    nav.run()
    await nav.settled()
    #expect(try requests(in: folder).isEmpty)
  } else {
    #expect(nav.selected?.row.subtitle == "Open in Terminal")
  }
  nav.editInput("> echo edited > file")
  nav.run()
  await nav.settled()
  let sent = try requests(in: folder)
  #expect(sent.map(\.action) == ["open-terminal"])
  #expect(sent.map { $0.fields["command"] } == ["echo edited > file"])
  await model.finish()
}

@MainActor @Test func shellFastReturnFromAHintPreservesAnEscapedSpace() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try installShell(in: root)
  let model = LauncherModel.testing(in: root)
  let nav = model.navigator
  model.store.update { $0.extensions["shell"] = .object("runIn", .string("wicket")) }
  await model.extensions.reload()
  nav.input = "> "
  await nav.settled()
  #expect(nav.returnAction == nil)
  nav.editInput(#"> printf '[%s]' hello\ "#)
  nav.run()
  await nav.settled()
  #expect(nav.page?.blocks.map(\.renderedText) == ["[hello ]"])
  await model.finish()
}

@MainActor @Test func shellFastReturnRunsOnlyTheLastEditOnceAndRejectsStaleMenus() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try installShell(in: root)
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  model.store.update { $0.extensions["shell"] = .object("runIn", .string("wicket")) }
  await model.extensions.reload()
  nav.input = "> echo old >> runs"
  await nav.settled()
  let old = try #require(nav.selected)
  nav.editInput("> echo partial >> runs")
  nav.runRow(old, action: old.row.actions.first)
  nav.toggleActions()
  #expect(nav.results.first?.row.title == "Run in Wicket")
  nav.run()
  let command = "echo final >> runs; printf done"
  nav.editInput("> " + command)
  #expect(nav.selected == old)
  nav.run()
  await nav.settled()
  #expect(nav.viewTitle == command)
  #expect(nav.page?.blocks.map(\.renderedText) == ["done"])
  #expect(try String(contentsOf: root.appending(path: "runs"), encoding: .utf8) == "final\n")
  await model.finish()
}

@MainActor @Test func shellRootOffersBothDestinationsAndReturnCopiesOutputInWicket() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try installShell(in: root)
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  #expect(nav.agentConnected)
  await model.extensions.reload()
  let command = "echo run >> runs; printf hello"
  let input = "> " + command
  let runs = root.appending(path: "runs")
  nav.input = input
  await nav.settled()
  #expect(nav.results.map(\.row.title) == [command])
  #expect(nav.selected?.row.subtitle == "Open in Terminal")
  nav.toggleActions()
  #expect(nav.results.prefix(2).map(\.row.title) == ["Open in Terminal", "Run in Wicket"])
  nav.toggleActions()
  #expect(!FileManager.default.fileExists(atPath: runs.path))

  model.store.update { $0.extensions["shell"] = .object("runIn", .string("wicket")) }
  nav.refresh()
  await nav.settled()
  #expect(nav.selected?.row.subtitle == "Run in Wicket")
  nav.toggleActions()
  #expect(nav.results.prefix(2).map(\.row.title) == ["Run in Wicket", "Open in Terminal"])
  nav.toggleActions()
  nav.run()
  await nav.settled()
  #expect(nav.viewTitle == command)
  #expect(nav.page?.blocks.map(\.renderedText) == ["hello"])
  #expect(nav.viewActions.map(\.label) == ["Copy Output", "Open in Terminal"])
  nav.run()
  let copies = surface.effects.compactMap { effect -> RowAction? in
    guard case .run(let action, _) = effect else { return nil }
    return action
  }
  #expect(copies.map(\.kind) == [.copy("hello", concealed: true)])

  nav.refresh()
  await nav.settled()
  #expect(nav.page == nil && nav.results.map(\.row.title) == [command])
  #expect(nav.escape())
  await nav.settled()
  #expect(nav.command == nil && nav.input == input && nav.selected?.row.title == command)
  #expect(try String(contentsOf: runs, encoding: .utf8) == "run\n")

  nav.input = "> true"
  await nav.settled()
  nav.run()
  await nav.settled()
  #expect(surface.count(.hide) == 1 && nav.command == nil)
  await model.finish()
  #expect(!FileManager.default.fileExists(atPath: root.appending(path: "usage.json").path))
}

@MainActor @Test(arguments: [false, true])
func shellCancellationStopsTheCommandAndItsChild(hide: Bool) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try installShell(in: root)
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  surface.onEffect = { if $0 == .hide { nav.dismiss() } }
  nav.arrivalDeadline = .seconds(30)
  model.store.update { $0.extensions["shell"] = .object("runIn", .string("wicket")) }
  await model.extensions.reload()
  let input = #"> echo run >> runs; sleep 30 & printf '%s %s\n' "$$" "$!" > pids; wait"#
  let pidFile = root.appending(path: "pids")
  nav.input = input
  await nav.settled()
  nav.run()
  try #require(
    await eventually(within: .seconds(3)) {
      (try? String(contentsOf: pidFile, encoding: .utf8).hasSuffix("\n")) == true
    })
  let pids = try String(contentsOf: pidFile, encoding: .utf8).split(whereSeparator: \.isWhitespace)
    .compactMap { pid_t($0) }
  try #require(pids.count == 2 && pids.allSatisfy { kill($0, 0) == 0 })
  #expect(nav.returnAction == nil)
  nav.run()
  nav.passDeadline()
  #expect(nav.command?.runningSubmission == true && nav.returnAction == nil)
  nav.run()
  if hide {
    surface.perform(.hide)
    #expect(nav.input.isEmpty)
  } else {
    #expect(nav.escape())
    await nav.settled()
    #expect(nav.input == input && nav.selected?.row.title == String(input.dropFirst(2)))
  }
  #expect(nav.command == nil)
  #expect(await eventually(within: .seconds(3)) { pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } })
  #expect(try String(contentsOf: root.appending(path: "runs"), encoding: .utf8) == "run\n")
  await model.finish()
}

@MainActor @Test func shellHeadlessActionReturnsAViewOrSilentSuccess() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try installShell(in: root)
  let args = ["--extension", "shell", "--action", "run-in-wicket", "--fields"]
  let command = #"""
    printf '%s\n' "$PWD" "${TERM-unset}" "${WICKET_DATA_DIR-unset}" "${PYTHONDONTWRITEBYTECODE-unset}"; printf error >&2; printf end; exit 7
    """#
  let fields = try JSONEncoder().encode(["command": command])
  let (status, json) = try await cli(root, args + [String(decoding: fields, as: UTF8.self)], official: false)
  #expect(status == 0 && json["title"] == .string(command))
  #expect(json["body"].string?.contains("Exit 7") == true)
  #expect(json["actions"].array.map { $0["title"].string } == ["Open in Terminal", "Copy Output"])
  let output = try #require(json["actions"].array.last?["text"].string)
  let lines = output.split(separator: "\n")
  let home = URL(fileURLWithPath: String(try #require(lines.first))).resolvingSymlinksInPath()
  #expect(home.path == root.resolvingSymlinksInPath().path)
  #expect(Array(lines.dropFirst()) == ["dumb", "unset", "unset", "errorend"])
  let (silentStatus, silent) = try await cli(root, args + [#"{"command":"cat"}"#], official: false)
  #expect(silentStatus == 0 && silent == .object([:]))
}

@Test func shellLoadsZshAliasesAndDiscardsStartupNoise() throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  try "echo startup; echo startup_error >&2; alias greet='printf hello'\n"
    .write(to: home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)
  let process = Process()
  process.executableURL = officialExtensions.appending(path: "shell/main")
  process.environment = ["HOME": home.path, "ZDOTDIR": home.path, "SHELL": "/bin/zsh", "PATH": "/bin"]
  let input = Pipe()
  let output = Pipe()
  let errors = Pipe()
  process.standardInput = input
  process.standardOutput = output
  process.standardError = errors
  try process.run()
  let request =
    #"{"event":"action","action":"run-in-wicket","fields":{"command":"greet; echo error >&2; exit 2"}}"#
  try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
  try input.fileHandleForWriting.close()
  let view = try JSONDecoder().decode(
    ProviderView.self, from: output.fileHandleForReading.readDataToEndOfFile())
  process.waitUntilExit()
  #expect(process.terminationStatus == 0 && errors.fileHandleForReading.readDataToEndOfFile().isEmpty)
  #expect(view.body?.contains("Exit 2") == true)
  #expect(view.actions.last?.kind == .copy("helloerror\n", concealed: true))
}

@MainActor @Test func shellLimitKillsTheProcessGroupAndKeepsPartialOutput() async throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  let command = #"/bin/sh -c '/bin/sleep 30 & echo "$!"; wait' & echo "$!"; wait"#
  let output = runCommand(command, home: home.path, shell: "/bin/sh", limit: .milliseconds(500))
  let pids = output.text.split(separator: "\n").compactMap { pid_t($0) }
  #expect(output.stopped, "Unexpected shell exit \(output.exit)")
  #expect(pids.count == 2)
  #expect(await eventually(within: .seconds(3)) { pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH } })
  let view = try JSONDecoder().decode(ProviderView.self, from: Data(resultPage(command, output: output).utf8))
  #expect(view.body?.contains("Stopped after 8 s") == true)
  #expect(view.actions.map(\.label) == ["Open in Terminal", "Copy Output"])
}

@Test func shellFinishesWhenTheShellExitsWhileABackgroundJobHoldsThePipe() throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  let output = runCommand(
    "printf done; /bin/sleep 30 &", home: home.path, shell: "/bin/sh", limit: .seconds(2))
  #expect(output.exit == 0 && !output.stopped && output.text == "done")
}

@Test func shellKeepsTheTailOfManyLinesAndCapsLongOutputInBytes() throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  let lines = runCommand("/usr/bin/jot 205", home: home.path, shell: "/bin/sh")
  #expect(lines.truncated && lines.text == (6...205).map { "\($0)\n" }.joined())
  let bytes = runCommand(
    "printf start; /usr/bin/jot -b 'é' -s '' 20000; printf end", home: home.path, shell: "/bin/sh")
  #expect(bytes.truncated && bytes.text.utf8.count <= 32 * 1024)
  #expect(bytes.text.hasSuffix("é\nend") && !bytes.text.contains("�"))
  #expect(resultPage("jot", output: bytes).contains("Output truncated"))
}

@Test func shellStripsTerminalEscapesAndKeepsBackticksInTheCodeBlock() throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  let command = #"printf '\033[32mold\033[0m\rnewé\b!\007\001\177\r\n\033]0;title\007````\n\033(Bend'"#
  let output = runCommand(command, home: home.path, shell: "/bin/sh")
  #expect(output.exit == 0 && output.text == "new!\n````\nend")
  let view = try JSONDecoder().decode(ProviderView.self, from: Data(resultPage(command, output: output).utf8))
  #expect(view.body == "`````\nnew!\n````\nend\n`````")
  #expect(view.actions.first?.kind == .copy(output.text, concealed: true))
}

@Test func shellKeepsTabsAndBreaksABacktickRunNoFenceCanOutgrow() throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  #expect(runCommand(#"printf 'a\tb\n'"#, home: home.path, shell: "/bin/sh").text == "a\tb\n")
  let run = String(repeating: "`", count: 300)
  let output = CommandOutput(
    text: run + "\n<badge label=\"x\"/>\n", exit: 0, stopped: false, truncated: false)
  let view = try JSONDecoder().decode(ProviderView.self, from: Data(resultPage("cat", output: output).utf8))
  let fence = String(repeating: "`", count: 200)
  let broken = String(repeating: "`", count: 199) + " " + String(repeating: "`", count: 101)
  #expect(view.body == fence + "\n" + broken + "\n<badge label=\"x\"/>\n" + fence)
  #expect(view.actions.first?.kind == .copy(output.text, concealed: true))
}

@Test(arguments: ["view", "match"])
func shellNeverRunsOnAnUnsubmittedRequest(event: String) throws {
  let home = try scratch()
  defer { try? FileManager.default.removeItem(at: home) }
  let path = home.appending(path: "ran").path
  let command = "touch " + singleQuoted(path)
  let request: JSON = .object([
    "event": .string(event), "action": .string("run-in-wicket"), "input": .string("> " + command),
    "fields": .object(["command": .string(command)]),
  ])
  let view = try JSONDecoder().decode(ProviderView.self, from: Data(answer(request).utf8))
  #expect(view.items.first?.title == command)
  #expect(!FileManager.default.fileExists(atPath: path))
}
