// Plain Swift with Darwin, without Foundation, which would cost about 10 ms per process: the root row
// runs on every keystroke that starts with `>`. After editing, build it with `swiftc -O *.swift -o main`.
import Darwin

// MARK: - Views

private enum Titles {
  static let terminal = "Open in Terminal"
}

private func terminalAction(_ command: String) -> String {
  """
  {"type":"run","title":"\(Titles.terminal)","action":"open-terminal","fields":{"command":\(quoted(command))},"background":true}
  """
}

private func row(_ command: String, inWicket: Bool) -> String {
  guard !command.isEmpty else {
    let destination =
      inWicket
      ? #"{"action":"run-in-wicket","push":true}"#
      : #"{"action":"open-terminal","background":true}"#
    return """
      {"items":[{"id":"run","title":"Type a command after >","icon":"terminal","pendingRun":\(destination)}]}
      """
  }
  let wicketTitle = "Run in Wicket"
  let wicket = """
    {"type":"run","title":"\(wicketTitle)","action":"run-in-wicket","fields":{"command":\(quoted(command))},"push":true}
    """
  let terminal = terminalAction(command)
  let actions = inWicket ? [wicket, terminal] : [terminal, wicket]
  let subtitle = inWicket ? wicketTitle : Titles.terminal
  return """
    {"items":[{"id":"run","title":\(quoted(command)),"subtitle":"\(subtitle)","icon":"terminal","actions":[\(actions.joined(separator: ","))]}]}
    """
}

func resultPage(_ command: String, output: CommandOutput) -> String {
  guard output.stopped || output.exit != 0 || !output.text.isEmpty || output.truncated else { return "" }
  var blocks: [String] = []
  if output.stopped {
    blocks.append(#"<badge label="Stopped after 8 s" tone="warning"/>"#)
  } else if output.exit != 0 {
    blocks.append(#"<badge label="Exit \#(output.exit)" tone="negative"/>"#)
  }
  if !output.text.isEmpty {
    // The fence outgrows every backtick run in the output. Markdown counts at most 255 backticks in an
    // opening fence, so a longer run would close the block and turn the rest into page markup: the page
    // shows such a run with spaces in it.
    var shown: [UInt8] = []
    var longest = 2
    var run = 0
    for byte in output.text.utf8 {
      run = byte == 96 ? run + 1 : 0
      if run == 200 {
        shown.append(32)
        run = 1
      }
      shown.append(byte)
      longest = max(longest, run)
    }
    let fence = String(repeating: "`", count: longest + 1)
    let newline = shown.last == 10 ? "" : "\n"
    blocks.append(fence + "\n" + String(decoding: shown, as: UTF8.self) + newline + fence)
  }
  if output.truncated { blocks.append("Output truncated to the last 200 lines and 32 KiB.") }
  let copy = """
    {"type":"copy","title":"Copy Output","text":\(quoted(output.text)),"concealed":true}
    """
  let terminal = terminalAction(command)
  let actions = output.stopped || output.exit != 0 ? [terminal, copy] : [copy, terminal]
  return """
    {"title":\(quoted(command)),"body":\(quoted(blocks.joined(separator: "\n\n"))),"actions":[\(actions.joined(separator: ","))]}
    """
}

func failed(_ diagnostic: String) -> String {
  #"{"diagnostic":"\#(diagnostic)","items":[{"id":"failed","title":"Could not open the terminal","icon":"exclamationmark.triangle","actions":[]}]}"#
}

// MARK: - The terminal

// Functions, not stored globals: a test of the functions here never runs this file's top-level code,
// which is what sets a global.

/// The user's temporary folder: `TMPDIR`, which macOS sets for every app, else the system's answer.
func temporaryFolder() -> String {
  if let folder = getenv("TMPDIR"), folder.pointee != 0 {
    var path = String(cString: folder)
    while path.count > 1, path.hasSuffix("/") { path.removeLast() }
    return path
  }
  var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
  let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
  guard length > 0 else { return "/tmp" }
  // CChar is signed: a byte of a non-ASCII name is negative, so it is reinterpreted, never converted.
  let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
  return String(String(decoding: bytes, as: UTF8.self).dropLast())
}
func homeFolder() -> String { getenv("HOME").map { String(cString: $0) } ?? "/" }
/// The user's shell, or zsh, macOS's default, when `SHELL` names none.
func loginShell() -> String {
  guard let value = getenv("SHELL").map({ String(cString: $0) }), value.hasPrefix("/"),
    access(value, X_OK) == 0
  else { return "/bin/zsh" }
  return value
}
/// A word the shell reads literally.
func singleQuoted(_ text: String) -> String {
  "'" + text.split(separator: "'", omittingEmptySubsequences: false).joined(separator: #"'\''"#) + "'"
}
/// A `.command` file for the terminal: it goes to the folder, runs the command in a login shell,
/// then stays in an interactive shell there. The command's shell is interactive too, so it reads the rc
/// file (`~/.zshrc`) where the user's aliases and functions live, as if typed at the prompt. An interactive
/// zsh hangs up its background jobs when it exits, so `NO_HUP` keeps a `command &` running past it.
func terminalScript(_ command: String, folder: String, shell: String) -> String {
  let options = shell.hasSuffix("/zsh") ? " -l -i -o NO_HUP -c " : " -l -i -c "
  return "#!/bin/sh\ncd " + singleQuoted(folder) + " || exit 1\n" + singleQuoted(shell) + options
    + singleQuoted(command) + "\nexec " + singleQuoted(shell) + " -l\n"
}
/// Writes the text to a new `wicket-shell-<random>.command` in `folder`, executable by the owner only, and
/// returns its path; nil when it could not. The name is created exclusively (`mkstemps`: `O_CREAT|O_EXCL`,
/// so an existing file or symlink is never followed or overwritten), and a partial file is removed.
func writeCommandFile(_ text: String, in folder: String) -> String? {
  var template = Array((folder + "/wicket-shell-XXXXXXXXXX.command").utf8CString)
  let file = mkstemps(&template, 8)
  guard file >= 0 else { return nil }
  let path = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  let bytes = Array(text.utf8)
  let written = fchmod(file, 0o700) == 0 && write(file, bytes, bytes.count) == bytes.count
  close(file)
  guard written else {
    unlink(path)
    return nil
  }
  return path
}
/// Removes the `.command` files of earlier runs once the terminal had a minute to open them: `open`
/// returns before the terminal reads the file, so a run cannot delete its own.
func sweep(_ folder: String, now: time_t = time(nil)) {
  guard let directory = opendir(folder) else { return }
  defer { closedir(directory) }
  while let entry = readdir(directory) {
    let name = withUnsafeBytes(of: entry.pointee.d_name) {
      String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    let path = folder + "/" + name
    var info = stat()
    guard name.hasPrefix("wicket-shell-"), name.hasSuffix(".command"), lstat(path, &info) == 0,
      now - info.st_mtimespec.tv_sec > 60
    else { continue }
    unlink(path)
  }
}
/// macOS reports whether it could hand off the file, without waiting for the terminal to finish.
func openFile(_ words: [String]) -> Bool {
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  for descriptor: Int32 in 0...2 {
    posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0)
  }
  let argv = words.map { strdup($0) } + [nil]
  defer { for pointer in argv { free(pointer) } }
  var pid: pid_t = 0
  guard posix_spawn(&pid, "/usr/bin/open", &actions, nil, argv, environ) == 0 else { return false }
  var status: Int32 = 0
  var result: pid_t
  repeat { result = waitpid(pid, &status, 0) } while result == -1 && errno == EINTR
  return result == pid && status == 0
}

// MARK: - The request

func answer(
  _ request: JSON?, temporary: String = temporaryFolder(), open: ([String]) -> Bool = openFile
) -> String {
  let fields = request?["fields"]
  let query = fields?["query"]?.string
  let submitted = request?["event"]?.string == "action"
  var input = (query ?? request?["input"]?.string ?? "").drop { $0 == " " }
  if input.first == ">" { input = input.dropFirst().drop { $0 == " " } }
  // A trailing space can be escaped and part of the final argument.
  let command = !submitted && query != nil ? String(input) : fields?["command"]?.string ?? String(input)
  let inWicket = request?["settings"]?["runIn"]?.string == "wicket"
  guard submitted, !command.isEmpty else {
    return row(command, inWicket: inWicket)
  }
  switch request?["action"]?.string {
  case "run-in-wicket": return resultPage(command, output: runCommand(command))
  case "open-terminal": break
  default: return #"{"body":"Unknown Shell action."}"#
  }
  sweep(temporary)
  let script = terminalScript(command, folder: homeFolder(), shell: loginShell())
  guard let path = writeCommandFile(script, in: temporary) else { return failed("storage") }
  if let bundleID = request?["settings"]?["terminal"]?.string, bundleID != "default",
    open(["/usr/bin/open", "-b", bundleID, path])
  {
    return ""
  }
  guard open(["/usr/bin/open", path]) else {
    unlink(path)
    return failed("launch")
  }
  return ""
}

let response = answer(JSON.standardInput())
if !response.isEmpty { print(response) }
