import AppKit
import ScreenCaptureKit
import Testing

@testable import WicketApp

// Opt-in recording of the launcher for the landing page (`site/`): the real panel with real glass over a
// wallpaper, one PNG per moment and an ffmpeg list saying how long each moment lasts.
//
//   WICKET_DEMO_DIR=$(mktemp -d) WICKET_DEMO_WALLPAPER=$PWD/site/assets/seceda.webp \
//     swift test --filter demoCapture
//
// Unlike `panelCapture` this shows two windows, because glass renders only in the window server: the
// wallpaper and the panel over it, on the main display, which must be awake (`caffeinate -u` wakes it
// under a closed lid) and needs Screen Recording allowed for the process running the tests. Only those two
// windows are read back, so nothing else on the screen is recorded. No real agent, microphone, config
// folder or synthetic input is used.

private let demoDirectory = ProcessInfo.processInfo.environment["WICKET_DEMO_DIR"]
private let demoWallpaper = ProcessInfo.processInfo.environment["WICKET_DEMO_WALLPAPER"]

/// The storage and Stocks answers, with sample figures.
private let demoTurns: [(question: String, answer: String)] = [
  (
    "What is taking up space on my Mac?",
    """
    <tile layout="summary" value="212 GB" title="Free space" subtitle="Your 1 TB disk is 79% full."/>
    <chart title="Macintosh HD" unit="GB">
    <share label="Photos" value="286"/>
    <share label="Movies" value="164"/>
    <share label="Apps" value="121"/>
    <share label="Other" value="217"/>
    <share label="Free" value="212" rest="true"/>
    </chart>
    ### Largest folders
    <row icon="photo.on.rectangle" title="Photos Library" subtitle="Pictures" value="286 GB"/>
    <row icon="film" title="Final Cut projects" subtitle="Movies" value="131 GB"/>
    """
  ),
  (
    "Make an extension for stock prices",
    """
    # Stocks is ready
    Type `stocks` and a ticker, such as `stocks AAPL`, to look up a price.
    <card icon="chart.line.uptrend.xyaxis">
    ## Stocks
    <row label="Keyword" value="stocks"/>
    <row label="Shows" value="Price, day change and a chart by month"/>
    <row label="Saved in" value="extensions/stocks"/>
    </card>
    <row layout="featured" icon="chart.line.uptrend.xyaxis" title="Try a ticker" open="wicket://stocks" action="Open Stocks"/>
    """
  ),
]

/// The extension the second answer built, as the agent would leave it in the working folder: sample
/// figures for two tickers. A shell script, because `wicket-js` exists only inside an app bundle.
private func installDemoStocks(in folder: URL) throws {
  let stocks = folder.appending(path: "extensions/stocks")
  try FileManager.default.createDirectory(at: stocks, withIntermediateDirectories: true)
  let manifest = #"""
    {"contract":3,"name":"Stocks","keyword":"stocks","icon":"chart.line.uptrend.xyaxis","mode":"submit",
     "command":["./main.sh"],
     "fields":[{"name":"ticker","type":"text","description":"Look up a ticker","placeholder":"Ticker"}]}
    """#
  try Data(manifest.utf8).write(to: stocks.appending(path: "wicket.json"))
  let program = #"""
    #!/bin/sh
    case "$(cat)" in
    *'"ticker":"AAPL"'*)
      cat <<'PAGE'
    # $284.15
    Apple Inc. · AAPL <badge label="+1.2% today" tone="positive"/>
    <columns>
    <card icon="chart.line.uptrend.xyaxis">
    ## Key figures
    <row label="Open" value="281.02"/>
    <row label="Day low" value="280.40"/>
    <row label="52W high" value="291.40"/>
    <row label="Market cap" value="$4.2T"/>
    </card>
    <chart title="Change by month" unit="%" labels="Dec,Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov">
    <column values="1.8,-2.9,2.1,-7.8,-7.0,2.8,5.8,4.9,3.7,5.0,4.9,5.4"/>
    </chart>
    </columns>
    PAGE
      ;;
    *'"ticker":"NVDA"'*)
      cat <<'PAGE'
    # $183.42
    NVIDIA Corp. · NVDA <badge label="-1.6% today" tone="negative"/>
    <columns>
    <card icon="chart.line.uptrend.xyaxis">
    ## Key figures
    <row label="Open" value="186.30"/>
    <row label="Day low" value="181.65"/>
    <row label="52W high" value="212.16"/>
    <row label="Market cap" value="$4.5T"/>
    </card>
    <chart title="Change by month" unit="%" labels="Dec,Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov">
    <column values="8.2,12.4,-5.7,3.8,11.3,-9.6,6.2,2.1,-4.8,13.5,4.6,-7.2"/>
    </chart>
    </columns>
    PAGE
      ;;
    *) echo 'Type a ticker, such as `AAPL`, and press Return.' ;;
    esac
    """#
  let script = stocks.appending(path: "main.sh")
  try Data(program.utf8).write(to: script)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
}

/// The answer pictured in the grid's "Answers in UI" cell: sample figures.
private let demoPage = (
  question: "How is the S&P 500 doing this year?",
  answer: """
  <tile layout="summary" value="6,712" title="S&P 500" subtitle="Friday’s close, just below the yearly high."/>
  <tile label="Year to date" icon="chart.line.uptrend.xyaxis" title="+14.2%" subtitle="5,877 → 6,712"/>
  <tile label="High" icon="arrow.up.right" title="6,790" subtitle="12 November"/>
  <tile label="Low" icon="arrow.down.right" title="5,480" subtitle="8 April"/>
  <chart title="Return since January" unit="%" labels="Jan,Feb,Mar,Apr,May,Jun,Jul,Aug,Sep,Oct,Nov">
  <area values="1.1,0.1,-4.5,-5.2,0.6,5.5,7.9,9.9,13.8,14.7,14.2"/>
  </chart>
  """
)

/// The wallpaper window, and the frames read back from it and the panel.
@MainActor private final class DemoStage {
  /// The landing page's stage, in points; the pill sits `inset` below its top edge.
  static let size = NSSize(width: 1040, height: 628)
  static let inset: CGFloat = 52
  let window: NSWindow
  private let output: URL
  private var filters: [Set<CGWindowID>: SCContentFilter] = [:]
  private var frames: [(file: String, seconds: Double)] = []
  private var still: String?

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
      // The panel opens on the display under the pointer, and the wallpaper follows it there.
      let key = NSDeviceDescriptionKey("NSScreenNumber")
      let number = window.screen?.deviceDescription[key] as? CGDirectDisplayID
      let display = try #require(content.displays.first { $0.displayID == number })
      let shared = content.windows.filter { ids.contains($0.windowID) }
      try #require(shared.count == ids.count, "The windows are not on screen. Is the display awake?")
      filters[ids] = SCContentFilter(display: display, including: shared)
    }
    let screen = try #require(window.screen)
    let configuration = SCStreamConfiguration()
    configuration.sourceRect = CGRect(
      x: window.frame.minX - screen.frame.minX, y: screen.frame.maxY - window.frame.maxY,
      width: Self.size.width,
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

  /// A single picture for the page's grid, outside the recording.
  func write(_ image: CGImage, named name: String) throws {
    let destination = try #require(
      CGImageDestinationCreateWithURL(
        output.appending(path: name + ".png") as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
  }

  /// The last moment added is the one the page shows before the recording plays.
  func keepAsStill() { still = frames.last?.file }

  /// The list ffmpeg's concat demuxer reads; it shows the last file for its duration only when named twice.
  func finish(openingWithWallpaperFor seconds: Double) throws {
    if let still {
      try FileManager.default.copyItem(
        at: output.appending(path: still), to: output.appending(path: "still.png"))
    }
    // Reuse the closing wallpaper once the window server has settled, so the loop joins cleanly.
    let wallpaper = try #require(frames.last?.file)
    var list = "ffconcat version 1.0\n"
    for frame in [(file: wallpaper, seconds: seconds)] + frames {
      // The image demuxer defaults to 25 fps, which would round away steps of the orb.
      list += "file '\(frame.file)'\noption framerate 60\nduration \(String(format: "%.6f", frame.seconds))\n"
    }
    list += "file '\(wallpaper)'\noption framerate 60\n"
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
  // The page is in English, so numbers are written the American way whatever this Mac's region is.
  var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
  arguments["AppleLocale"] = "en_US"
  UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
  try #require(ProviderRequest.NumberMarks.current.decimal == ".")
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let output = URL(fileURLWithPath: try #require(demoDirectory)).appending(path: dark ? "dark" : "light")
  // Never a folder that is already there: its files would mix with this run's, and clearing it could
  // remove something that is not a recording.
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)

  let model = LauncherModel.testing(in: folder, official: true)
  // The recorded meeting is in progress, so Calendar features its Join Zoom action.
  try installCalendarFixture(CalendarWeek.recorded(), in: folder)
  model.store.update {
    $0.resultsOnlyWhenTyping = true
    $0.voice.listenOnOpen = false
    // Caffeinate would lead the empty root and show its field slots in the pill.
    $0.providers.append(.init("extension:caffeinate", enabled: false))
  }
  model.store.start()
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

  // The time shown when a turn completes must match the reel, independent of capture speed.
  var time = Date.now
  model.agent.turnNow = { time }

  /// A blinking caret would be caught on or off at random, and flickers where the orb is stepped.
  func steadyCaret(in view: NSView?) {
    (view as? NSTextInsertionIndicator)?.displayMode = .visible
    for child in view?.subviews ?? [] { steadyCaret(in: child) }
  }
  /// Lets AppKit commit and the window server draw what the screens now show, then keeps it.
  func shot(_ seconds: Double, of windows: [NSWindow]? = nil) async throws {
    await model.navigator.settled()
    panel.contentView?.layoutSubtreeIfNeeded()
    steadyCaret(in: panel.contentView)
    try await Task.sleep(for: .milliseconds(160))
    try stage.add(try await stage.capture(windows ?? [stage.window, panel]), for: seconds)
    time += seconds
  }
  func type(_ text: String) async throws {
    // Keep an uneven rhythm. Long questions go faster and skip the extra pause at spaces.
    let rhythm = [0.07, 0.1, 0.06, 0.09, 0.08]
    let quick = text.count > 20
    for (count, end) in text.indices.enumerated() {
      model.navigator.input = String(text[...end])
      let delay = rhythm[count % rhythm.count]
      try await shot(quick ? delay * 0.55 : (text[end] == " " ? 0.13 : delay))
    }
  }

  /// Back to the empty launcher, as Escape steps there from a page or a conversation.
  func leave() async {
    for _ in 0..<4 where model.agent.active || model.navigator.command != nil {
      _ = model.navigator.escape()
      await model.navigator.settled()
    }
    model.navigator.input = ""
  }
  func home() async throws {
    await leave()
    try await shot(0.25)
  }
  /// A question typed and sent, the orb while the agent works, then its answer.
  func ask(
    _ turn: (question: String, answer: String), workingSteps: Int, reading seconds: Double,
    background: Bool = false, working: () async throws -> Void = {}
  ) async throws {
    try await type(turn.question)
    try await shot(0.35)
    let agent = FakeAgent()
    model.agent.connect = { _, _, _ in agent }
    // Stepping takes longer than the half minute a silent agent is given to start.
    model.agent.startupLimit = .seconds(600)
    if model.navigator.agentScreen == nil {
      model.navigator.askAgent()
    } else {
      try #require(model.activateReturn())
    }
    #expect(await eventually { agent.running })
    // The orb is stepped a sixtieth of a second at a time: reading the screen back in real time keeps
    // about twenty uneven frames a second, which stutters.
    for step in 0..<workingSteps {
      if background && step == workingSteps / 2 {
        try #require(model.navigator.escape())
        await model.navigator.settled()
        try #require(model.navigator.presentation.inlineReturnLabel == "Resume")
      }
      controller.frozenTurnElapsed = Double(step) / 60
      steadyCaret(in: panel.contentView)
      try await Task.sleep(for: .milliseconds(50))
      try stage.add(try await stage.capture([stage.window, panel]), for: 1.0 / 60)
    }
    time += Double(workingSteps) / 60
    controller.frozenTurnElapsed = nil
    if background {
      try await type("30% of 120")
      try #require(model.navigator.selected?.row.title == "36")
      try await shot(1.6)
    }
    try await working()
    agent.text(turn.answer)
    agent.end()
    #expect(await eventually { !model.agent.busy && agent.stopped })
    try #require(model.agent.answer == turn.answer, "The turn did not end with its answer")
    if background {
      model.navigator.input = ""
      try await shot(1.2)
      try #require(model.navigator.presentation.inlineReturnLabel == "Read")
      try #require(model.activateReturn())
    }
    try await Task.sleep(for: .milliseconds(400))
    try await shot(seconds)
  }
  func setOpacity(_ opacity: Double) async throws {
    try ConfigurationFile(url: model.store.url).set("opacity", to: opacity)
    try #require(await eventually(within: .seconds(3)) { model.configuration.opacity == opacity })
  }

  try await home()

  try await type("90 min in hours")
  try #require(model.navigator.selected?.row.title == "1.5 hours")
  try await shot(1.6)
  try await home()

  try await ask(demoTurns[0], workingSteps: 120, reading: 3.8)
  stage.keepAsStill()
  try await home()

  // Complete the city in one edit so only the seeded Berlin forecast is requested.
  try await type("weather ")
  model.navigator.input = "weather Berlin"
  try await shot(1.6)
  try #require(model.navigator.selected?.row.id == "weather")
  try #require(model.activateReturn())
  try await shot(2.3)
  try await home()

  try await ask(demoTurns[1], workingSteps: 144, reading: 1.6, background: true) {
    try installDemoStocks(in: folder)
    await model.extensions.reload()
  }
  // The answer's last row opens what was built; each ticker is looked up with Return.
  model.navigator.move(1)
  try await shot(0.65)
  try #require(model.activateReturn())
  try await shot(0.65)
  try await type("AAPL")
  try await shot(0.35)
  try #require(model.activateReturn())
  try #require(await eventually { model.navigator.page?.blocks.first == .heading(1, "$284.15") })
  try await shot(2.2)
  model.navigator.input = ""
  try await shot(0.25)
  try await type("NVDA")
  try await shot(0.35)
  try #require(model.activateReturn())
  try #require(await eventually { model.navigator.page?.blocks.first == .heading(1, "$183.42") })
  try await shot(2.5)
  try await home()

  try await type("calendar")
  try await shot(0.55)
  try #require(model.activateReturn())
  await model.navigator.settled()
  let agenda = try #require(model.navigator.page)
  try #require(agenda.blocks.contains(.heading(3, "Today")))
  try await shot(2.5)
  model.navigator.changeField(
    .init(name: "view", value: "week", phase: .commit),
    turn: model.navigator.pageTurn)
  try #require(await eventually { model.navigator.page?.blocks.contains(where: \.isTimeline) == true })
  try await shot(2.3)
  try await home()

  try #require(model.configuration.opacity == 0)
  try await ask(
    ("Make the panel more solid", "I set the panel opacity to 40%."), workingSteps: 120, reading: 2.2
  ) {
    try await setOpacity(0.4)
  }
  try await ask(("A bit more", "I set the panel opacity to 60%."), workingSteps: 90, reading: 2) {
    try await setOpacity(0.6)
  }
  try #require(model.agent.previous.last?.question == "Make the panel more solid")
  controller.hide()
  try await shot(0.05, of: [stage.window])

  // Draw both grid pictures outside the recording, back at the default opacity.
  try await setOpacity(0)
  controller.show(listen: false)
  await leave()
  func picture(_ name: String) async throws {
    await model.navigator.settled()
    panel.contentView?.layoutSubtreeIfNeeded()
    steadyCaret(in: panel.contentView)
    try await Task.sleep(for: .milliseconds(400))
    try stage.write(try await stage.capture([stage.window, panel]), named: name)
  }
  model.navigator.input = "cal"
  try await picture("glass")
  try #require(model.navigator.results.contains { $0.row.title == "Calendar" })
  model.navigator.input = ""
  try await finishTurn(model, demoPage.question, demoPage.answer, elapsed: 3)
  try await picture("answer")

  try stage.finish(openingWithWallpaperFor: 0.05)
  await controller.finish()
  panel.close()
}
