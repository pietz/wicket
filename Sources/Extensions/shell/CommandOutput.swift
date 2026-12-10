import Darwin

struct CommandOutput {
  let text: String
  let exit: Int32
  var stopped = false
  var truncated = false
}

func runCommand(
  _ command: String, home: String = homeFolder(), shell: String = loginShell(),
  limit: Duration = .seconds(8)
) -> CommandOutput {
  let failed = CommandOutput(text: "Could not start the login shell.", exit: 1)
  var pipeFDs: [Int32] = [-1, -1]
  guard pipe2(&pipeFDs, O_CLOEXEC) == 0 else { return failed }
  let readFD = pipeFDs[0]
  let writeFD = pipeFDs[1]
  defer { close(readFD) }
  guard fcntl(readFD, F_SETFL, O_NONBLOCK) == 0 else {
    close(writeFD)
    return failed
  }
  let marker = "wicket-\(arc4random())"
  // Parse the command after the marker too, so syntax errors survive startup noise filtering.
  let script = "command printf '\\000%s\\000' \(marker); eval " + singleQuoted(command)
  let pid = startShell(shell, script: script, home: home, output: writeFD)
  close(writeFD)
  guard let pid else { return failed }

  let deadline = ContinuousClock.now + limit
  var tail = OutputTail(marker: [0] + marker.utf8 + [0])
  var buffer = [UInt8](repeating: 0, count: 8192)
  func readOutput(upTo count: Int) -> Int {
    let read = Darwin.read(readFD, &buffer, min(count, buffer.count))
    if read > 0 { tail.append(buffer.prefix(read)) }
    return read
  }
  var descriptor = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
  var stopped = false
  while true {
    var child = siginfo_t()
    // Keep the child unreaped until after the group signal, so its PID cannot be reused.
    let state = waitid(P_PID, id_t(pid), &child, WEXITED | WNOHANG | WNOWAIT)
    if child.si_pid != 0 || state != 0 && errno != EINTR { break }
    let left = deadline - .now
    if left <= .zero {
      stopped = true
      break
    }
    if poll(&descriptor, 1, Int32(max(1, min(10, left / .milliseconds(1))))) > 0,
      readOutput(upTo: buffer.count) == 0
    {
      descriptor.fd = -1
    }
  }
  kill(-pid, SIGKILL)
  // Read only what is queued now. An inherited write end can stay open after the shell exits.
  let fionread: UInt = 0x4004_667F  // Darwin's _IOR('f', 127, int), unavailable to Swift.
  var queued: Int32 = 0
  if ioctl(readFD, fionread, &queued) == 0 {
    while queued > 0 {
      let count = readOutput(upTo: Int(queued))
      if count <= 0 { break }
      queued -= Int32(count)
    }
  }
  var status: Int32 = 0
  var waited: pid_t
  repeat { waited = waitpid(pid, &status, 0) } while waited == -1 && errno == EINTR
  let signal = status & 0x7f
  let exit = waited == pid ? (signal == 0 ? (status >> 8) & 0xff : 128 + signal) : 1
  return tail.result(exit: exit, stopped: stopped)
}

private func startShell(_ shell: String, script: String, home: String, output: Int32) -> pid_t? {
  var attributes: posix_spawnattr_t?
  guard posix_spawnattr_init(&attributes) == 0 else { return nil }
  defer { posix_spawnattr_destroy(&attributes) }
  var actions: posix_spawn_file_actions_t?
  guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
  defer { posix_spawn_file_actions_destroy(&actions) }
  // Headless callers can have a controlling terminal even with all three streams redirected.
  let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
  guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0,
    posix_spawn_file_actions_addchdir(&actions, home) == 0,
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
    posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
    posix_spawn_file_actions_adddup2(&actions, output, STDERR_FILENO) == 0
  else { return nil }
  // Interactive zsh loads aliases. With no job control, its jobs stay in the group we can stop.
  let options = shell.hasSuffix("/zsh") ? ["-l", "-i", "-o", "NO_MONITOR", "-c"] : ["-l", "-c"]
  let argv = ([shell] + options + [script]).map { strdup($0) } + [nil]
  let homeVariable = strdup("HOME=" + home)
  let terminal = getenv("TERM") == nil ? strdup("TERM=dumb") : nil
  defer {
    for pointer in argv { free(pointer) }
    free(homeVariable)
    free(terminal)
  }
  var environment: [UnsafeMutablePointer<CChar>?] = []
  var variable = environ
  while let value = variable.pointee {
    let entry = String(cString: value)
    if !entry.hasPrefix("HOME="), !entry.hasPrefix("WICKET_DATA_DIR="),
      !entry.hasPrefix("PYTHONDONTWRITEBYTECODE=")
    {
      environment.append(value)
    }
    variable = variable.advanced(by: 1)
  }
  if let homeVariable { environment.append(homeVariable) }
  if let terminal { environment.append(terminal) }
  environment.append(nil)
  var pid: pid_t = 0
  return posix_spawn(&pid, shell, &actions, &attributes, argv, environment) == 0 ? pid : nil
}

private struct OutputTail {
  private static let byteLimit = 32 * 1024
  private enum Escape { case none, start, intermediate, csi, osc, string, stringEnd }
  let marker: [UInt8]
  private var matched = 0
  private var escape = Escape.none
  private var restartLine = false
  private var completed: [UInt8] = []
  private var line: [UInt8] = []
  private var lostCompleted = false
  private var lostLine = false

  mutating func append(_ bytes: ArraySlice<UInt8>) {
    for byte in bytes {
      if matched < marker.count {
        matched = byte == marker[matched] ? matched + 1 : (byte == marker[0] ? 1 : 0)
      } else if !escaped(byte) {
        switch byte {
        case 10:
          completed += line
          completed.append(byte)
          lostCompleted = lostCompleted || lostLine
          if completed.count > Self.byteLimit * 2 {
            completed.removeFirst(completed.count - Self.byteLimit)
            lostCompleted = true
          }
          clearLine()
        case 13: restartLine = true
        case 8, 9, 32...126, 128...255:
          if restartLine { clearLine() }
          if byte == 8 {
            while let last = line.popLast(), last & 0xc0 == 0x80 {}
          } else {
            line.append(byte)
            if line.count > Self.byteLimit * 2 {
              line.removeFirst(line.count - Self.byteLimit)
              lostLine = true
            }
          }
        default: break
        }
      }
    }
  }

  private mutating func clearLine() {
    restartLine = false
    lostLine = false
    line.removeAll(keepingCapacity: true)
  }

  private mutating func escaped(_ byte: UInt8) -> Bool {
    switch escape {
    case .none:
      if byte != 27 { return false }
      escape = .start
    case .start:
      switch byte {
      case 91: escape = .csi
      case 93: escape = .osc
      case 80, 88, 94, 95: escape = .string
      case 32...47: escape = .intermediate
      default: escape = .none
      }
    case .intermediate:
      if !(32...47).contains(byte) { escape = .none }
    case .csi:
      if (64...126).contains(byte) { escape = .none }
    case .osc:
      if byte == 7 { escape = .none } else if byte == 27 { escape = .stringEnd }
    case .string:
      if byte == 27 { escape = .stringEnd }
    case .stringEnd:
      escape = byte == 92 ? .none : .string
    }
    return true
  }

  func result(exit: Int32, stopped: Bool) -> CommandOutput {
    let bytes = completed + line
    var start = max(0, bytes.count - Self.byteLimit)
    var newlines = bytes.last == 10 ? -1 : 0
    for index in (start..<bytes.count).reversed() where bytes[index] == 10 {
      newlines += 1
      if newlines == 200 {
        start = index + 1
        break
      }
    }
    // Keep the cap after decoding too: a malformed UTF-8 byte can grow into a replacement character.
    if start > 0 || lostCompleted || lostLine {
      while start < bytes.count, bytes[start] & 0xc0 == 0x80 { start += 1 }
    }
    let decoded = String(decoding: bytes[start...], as: UTF8.self)
    var utf8 = decoded.utf8.suffix(Self.byteLimit)
    while let first = utf8.first, first & 0xc0 == 0x80 { utf8 = utf8.dropFirst() }
    return CommandOutput(
      text: String(decoding: utf8, as: UTF8.self), exit: exit, stopped: stopped,
      truncated: start > 0 || lostCompleted || lostLine || utf8.count < decoded.utf8.count)
  }
}
