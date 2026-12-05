import CryptoKit
import Darwin
import Foundation

struct ExtensionRunner: Sendable {
  let dataDirectory: URL
  var deadline: Duration = .seconds(10)
  var outputLimit = 1_048_576
  var stderrLimit = 262_144

  /// Runs the program for one request and returns the view it printed once it exited successfully within
  /// `deadline`, throwing its failure otherwise; cancelling stops the process.
  func run(_ command: ExtensionCommand, request: ProviderRequest) async throws -> ProviderView {
    try Task.checkCancellation()
    // The host answers a command without a program itself and never runs it.
    guard let argv = command.manifest.command else { throw ExtensionFailure("No command to run") }
    var environment = Launch.environment()
    environment["PYTHONDONTWRITEBYTECODE"] = "1"
    let executable: URL
    if argv[0] == "wicket-js" {
      guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "wicket-js"),
        FileManager.default.isExecutableFile(atPath: helper.path)
      else {
        throw ExtensionFailure(
          "Bundled wicket-js is missing or not executable. Reinstall Wicket to repair it.")
      }
      executable = helper
    } else if argv[0].contains("/") {
      executable =
        argv[0].hasPrefix("/") ? URL(fileURLWithPath: argv[0]) : command.folder.appending(path: argv[0])
      // Process reports a file without its execute bit as missing, which sends a repair the wrong way.
      if FileManager.default.fileExists(atPath: executable.path),
        !FileManager.default.isExecutableFile(atPath: executable.path)
      {
        throw ExtensionFailure("\(argv[0]) isn't executable: run chmod +x \(argv[0]) in its folder")
      }
    } else {
      guard let found = Launch.which(argv[0], in: environment) else {
        throw ExtensionFailure("Executable not found: \(argv[0])")
      }
      executable = found
    }
    let data = dataDirectory(for: command.id)
    try Self.preparePrivateDirectory(dataDirectory)
    try Self.preparePrivateDirectory(data)
    environment["WICKET_DATA_DIR"] = data.path
    if argv[0] == "wicket-js" {
      // Let a capped host call throw before the outer timeout stops the interpreter.
      let budget = max(.zero, deadline - .milliseconds(100))
      environment["WICKET_JS_DEADLINE_NS"] = String(
        DispatchTime.now().uptimeNanoseconds + UInt64(budget / .nanoseconds(1)))
    }
    let started = try Launch.start(
      executable, Array(argv.dropFirst()), in: command.folder, environment: environment)
    let tree = started.tree
    let stop: @Sendable () -> Void = { _ = tree.stop(after: .zero, grace: .milliseconds(100)) }
    let stdout = started.stdout.collect(limit: outputLimit, overflow: stop)
    let stderr = started.stderr.collect(limit: stderrLimit, tail: true, overflow: stop)
    tree.write(try JSONEncoder().encode(request) + Data([10]))
    tree.closeInput()
    return try await withTaskCancellationHandler {
      let exit = await tree.exit.value(within: deadline)
      _ = await tree.stop(after: .zero, grace: .milliseconds(100)).value
      let out = await stdout.value
      let err = await stderr.value
      try Task.checkCancellation()
      let diagnostic = String(decoding: err.data, as: UTF8.self)
      func failure(_ message: String) -> ExtensionFailure {
        var failure = ExtensionFailure(message)
        failure.stderr = diagnostic
        if case .status(let code) = exit { failure.exitCode = code }
        return failure
      }
      if out.exceeded { throw failure("Extension stdout exceeded \(outputLimit) bytes") }
      if err.exceeded { throw failure("Extension stderr exceeded \(stderrLimit) bytes") }
      guard let exit else { throw failure("Extension timed out after \(deadline)") }
      guard exit.isClean else { throw failure("Extension \(exit)") }
      // A view is JSON, which starts with `{`, and a broken one stays an error. Anything else is Markdown.
      let text = String(decoding: out.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty, request.event == .action {
        var view = ProviderView()
        view.completes = true
        return view
      }
      guard !text.isEmpty else { throw failure(ExtensionFailure.noView) }
      guard text.hasPrefix("{") else { return ProviderView(body: text) }
      let decoder = JSONDecoder()
      let warnings = ExtensionWarnings()
      decoder.userInfo[ExtensionWarnings.key] = warnings
      var view: ProviderView
      do {
        view = try decoder.decode(ProviderView.self, from: out.data)
      } catch is ProviderView.Empty {
        throw failure(ExtensionFailure.noView)
      } catch {
        throw failure("Invalid extension view at " + decodingMessage(error))
      }
      if view.save != nil, request.event != .action { throw failure("A save response needs an action") }
      view.warnings = warnings.messages
      if let body = view.body, body.contains("item") || !view.items.isEmpty && body.contains("id") {
        view.warnings += Page(body: body, items: view.items).warnings
      }
      return view
    } onCancel: {
      stop()
    }
  }
  func dataDirectory(for id: String) -> URL {
    // A fixed-length lowercase name preserves case distinctions on case-insensitive volumes.
    let digest = SHA256.hash(data: Data(id.precomposedStringWithCanonicalMapping.utf8))
    let name = digest.map { String(format: "%02x", $0) }.joined()
    return dataDirectory.appending(path: name, directoryHint: .isDirectory)
  }

  private static func preparePrivateDirectory(_ directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // Creation leaves existing permissions alone. Check the actual directory without following a link.
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    guard info.st_uid == geteuid() else {
      throw ExtensionFailure("Extension data directory is owned by another user: \(directory.path)")
    }
    if info.st_mode & 0o7777 != 0o700, fchmod(fd, 0o700) != 0 {
      throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
  }
}

struct ExtensionFailure: LocalizedError, Sendable {
  let message: String
  init(_ message: String) { self.message = message }
  var stderr = ""
  var exitCode: Int32?
  var errorDescription: String? {
    message + (stderr.isEmpty ? "" : "\n\nStderr (last 4 KiB):\n" + stderr)
  }
  static let noView = "Extension printed no view: expected items, body, fields or form."
}
