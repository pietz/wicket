import AppKit
import ScreenCaptureKit
import Testing

@testable import WicketApp

// Opt-in recording of the launcher for the landing page (`site/`): the real panel with real glass over a
// wallpaper, one PNG per moment and an ffmpeg list saying how long each moment lasts.
//
//   WICKET_DEMO_DIR=/tmp/demo WICKET_DEMO_WALLPAPER=$PWD/site/assets/seceda.webp \
//     swift test --filter demoCapture
//
// Unlike `panelCapture` this shows two windows, because glass renders only in the window server: the
// wallpaper and the panel over it, on the main display, which must be awake (`caffeinate -u` wakes it
// under a closed lid) and needs Screen Recording allowed for the process running the tests. Only those two
// windows are read back, so nothing else on the screen is recorded. No real agent, microphone, config
// folder or synthetic input is used.

private let demoDirectory = ProcessInfo.processInfo.environment["WICKET_DEMO_DIR"]
private let demoWallpaper = ProcessInfo.processInfo.environment["WICKET_DEMO_WALLPAPER"]

private let demoQuestion = "How did CI do this week?"
private let demoAnswer = """
  # Mostly green
  3 of 148 runs failed, all in Tuesday’s upload test.
  <columns>
  <tile label="Runs" icon="play.circle" title="148" subtitle="22 more than last week"/>
  <tile label="Passed" icon="checkmark.circle" title="98%" subtitle="145 of 148"/>
  <tile label="Median" icon="timer" title="6 min 12 s" subtitle="38 s faster"/>
  </columns>
  <chart title="Runs per day" labels="Mon,Tue,Wed,Thu,Fri,Sat,Sun" highlight="max">
  <column values="24,29,27,26,22,11,9"/>
  </chart>
  """

/// The wallpaper window, and the frames read back from it and the panel.
@MainActor private final class DemoStage {
  /// The landing page's stage, in points; the pill sits `inset` below its top edge.
  static let size = NSSize(width: 1040, height: 628)
  static let inset: CGFloat = 52
  let window: NSWindow
  private let output: URL
  private var filters: [Set<CGWindowID>: SCContentFilter] = [:]
  private var frames: [(file: String, seconds: Double)] = []

  init(wallpaper: URL, output: URL) throws {
    self.output = output
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.hasShadow = false
    window.isReleasedWhenClosed = false
    let image = try #require(NSImage(contentsOf: wallpaper), "Unreadable wallpaper")
    // The image covers the stage from its centre, as the page's `cover` does.
    let scale = max(Self.size.width / image.size.width, Self.size.height / image.size.height)
    let drawn = NSSize(width: image.size.width * scale, height: image.size.height * scale)
    let view = NSImageView(
      frame: NSRect(
        x: (Self.size.width - drawn.width) / 2, y: (Self.size.height - drawn.height) / 2,
        width: drawn.width, height: drawn.height))
    view.image = image
    view.imageScaling = .scaleAxesIndependently
    let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
    root.wantsLayer = true
    root.layer?.masksToBounds = true
    root.addSubview(view)
    window.contentView = root
  }

  /// Under the panel, whose top edge never moves.
  func place(under panel: NSPanel) {
    let top = panel.frame.maxY - PaletteLayout.margin + Self.inset
    window.setFrame(
      NSRect(
        x: (panel.frame.midX - Self.size.width / 2).rounded(), y: top - Self.size.height,
        width: Self.size.width, height: Self.size.height), display: true)
    window.orderFrontRegardless()
  }

  func capture(_ windows: [NSWindow]) async throws -> CGImage {
    let ids = Set(windows.map { CGWindowID($0.windowNumber) })
    if filters[ids] == nil {
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      let display = try #require(content.displays.first { $0.displayID == CGMainDisplayID() })
      let shared = content.windows.filter { ids.contains($0.windowID) }
      try #require(shared.count == ids.count, "The windows are not on screen. Is the display awake?")
      filters[ids] = SCContentFilter(display: display, including: shared)
    }
    let screen = try #require(NSScreen.screens.first)
    let configuration = SCStreamConfiguration()
    configuration.sourceRect = CGRect(
      x: window.frame.minX, y: screen.frame.maxY - window.frame.maxY, width: Self.size.width,
      height: Self.size.height)
    configuration.width = Int(Self.size.width * 2)
    configuration.height = Int(Self.size.height * 2)
    configuration.showsCursor = false
    configuration.colorSpaceName = CGColorSpace.sRGB
    return try await SCScreenshotManager.captureImage(
      contentFilter: try #require(filters[ids]), configuration: configuration)
  }

  /// One moment of the recording, shown for `seconds`.
  func add(_ image: CGImage, for seconds: Double) throws {
    let file = String(format: "f%04d.png", frames.count)
    let destination = try #require(
      CGImageDestinationCreateWithURL(
        output.appending(path: file) as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    frames.append((file, seconds))
  }

  /// The list ffmpeg's concat demuxer reads; it shows the last file for its duration only when named twice.
  func finish() throws {
    var list = "ffconcat version 1.0\n"
    for frame in frames {
      list += "file '\(frame.file)'\nduration \(String(format: "%.3f", frame.seconds))\n"
    }
    if let last = frames.last { list += "file '\(last.file)'\n" }
    try list.write(to: output.appending(path: "frames.txt"), atomically: true, encoding: .utf8)
    window.close()
  }
}

@MainActor
@Test(
  .enabled(
    if: demoDirectory != nil && demoWallpaper != nil,
    "Set WICKET_DEMO_DIR and WICKET_DEMO_WALLPAPER to record the panel on screen"),
  .serialized, arguments: [false, true])
func demoCapture(dark: Bool) async throws {
  NSApplication.shared.setActivationPolicy(.accessory)
  // A steady caret: a blinking one would be caught on or off at random.
  UserDefaults.standard.register(defaults: ["NSTextInsertionPointBlinkPeriodOff": 0])
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let output = URL(fileURLWithPath: try #require(demoDirectory)).appending(path: dark ? "dark" : "light")
  try? FileManager.default.removeItem(at: output)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

  let model = LauncherModel.testing(in: folder, bundled: bundledExtensions)
  model.store.update {
    $0.resultsOnlyWhenTyping = true
    $0.voice.listenOnOpen = false
    // Caffeinate would lead the empty root and show its field slots in the pill; Calendar would read this
    // Mac's events.
    for id in ["caffeinate", "calendar"] { $0.providers.append(.init("extension:" + id, enabled: false)) }
  }
  let runner = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
  try await seedRecordedWeather(in: runner.dataDirectory(for: "extension:weather"))
  await model.extensions.reload()
  let transcriber = FakeTranscriber()
  let panel = PalettePanel()
  panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  let controller = PaletteController(model: model, panel: panel, transcriber: { transcriber })
  let stage = try DemoStage(wallpaper: URL(fileURLWithPath: try #require(demoWallpaper)), output: output)
  controller.show(listen: false)
  stage.place(under: panel)

  /// Lets AppKit commit and the window server draw what the screens now show, then keeps it.
  func shot(_ seconds: Double, of windows: [NSWindow]? = nil) async throws {
    await model.navigator.settled()
    panel.contentView?.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))
    try stage.add(try await stage.capture(windows ?? [stage.window, panel]), for: seconds)
  }
  func type(_ text: String) async throws {
    // An uneven rhythm, slower over the spaces.
    let rhythm = [0.07, 0.1, 0.06, 0.09, 0.08]
    for (count, end) in text.indices.enumerated() {
      model.navigator.input = String(text[...end])
      try await shot(text[end] == " " ? 0.13 : rhythm[count % rhythm.count])
    }
  }

  try await shot(0.9, of: [stage.window])
  try await shot(1.1)
  for query in ["48 * 12.5", "weather Berlin"] {
    try await type(query)
    try await shot(2.1)
    model.navigator.input = ""
    try await shot(0.55)
  }
  try await type(demoQuestion)
  try await shot(0.8)

  // The turn's light is stepped a sixtieth of a second at a time: reading the screen back in real time
  // keeps about twenty uneven frames a second, which stutters.
  let agent = FakeAgent()
  model.agent.connect = { _, _, _ in agent }
  // Stepping takes longer than the half minute a silent agent is given to start.
  model.agent.startupLimit = .seconds(600)
  model.navigator.send(demoQuestion)
  #expect(await eventually { agent.running })
  for step in 0..<168 {
    controller.frozenLightElapsed = Double(step) / 60
    try await Task.sleep(for: .milliseconds(50))
    try stage.add(try await stage.capture([stage.window, panel]), for: 1.0 / 60)
  }
  controller.frozenLightElapsed = nil
  agent.text(demoAnswer)
  agent.end()
  #expect(await eventually { !model.agent.busy && agent.stopped })
  try #require(model.agent.answer == demoAnswer, "The turn did not end with its answer")
  try await Task.sleep(for: .milliseconds(400))
  try await shot(8)

  try stage.finish()
  await controller.finish()
  panel.close()
}
