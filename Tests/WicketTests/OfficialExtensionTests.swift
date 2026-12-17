import Foundation
import Testing

@testable import WicketApp

let testProducts: URL = {
  // SwiftPM puts resources beside the products, or inside the test bundle with swiftbuild.
  var directory = Bundle.module.bundleURL.deletingLastPathComponent()
  while directory.path != "/" {
    let wicket = directory.appending(path: "Wicket")
    if (try? wicket.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
      FileManager.default.isExecutableFile(atPath: wicket.path)
    {
      return directory
    }
    directory = directory.deletingLastPathComponent()
  }
  preconditionFailure("No Wicket executable beside the test products. Run Scripts/check.sh to build it.")
}()

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  .deletingLastPathComponent()
private let officialSources: [URL] = {
  let directories = try! FileManager.default.contentsOfDirectory(
    at: repository.appending(path: "Sources/Extensions"), includingPropertiesForKeys: nil)
  return directories.filter { directory in
    let manifest = directory.appending(path: "wicket.json").resolvingSymlinksInPath()
    return (try? manifest.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
  }.sorted { $0.lastPathComponent < $1.lastPathComponent }
}()

@Test func agentReadmeReferenceHasDocsForEveryOfficialExtension() {
  for directory in officialSources {
    let name = directory.lastPathComponent
    let readme = repository.appending(path: "docs/extensions/\(name).md")
    #expect((try? readme.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, "\(name)")
  }
}

@Test func siteInstallLinksMatchTheOfficialFolders() throws {
  let html = try String(
    contentsOf: repository.appending(path: "site/extensions/index.html"), encoding: .utf8)
  let links = html.matches(
    of: /href="wicket:\/\/settings\?input=extension-catalog&amp;focus=field:setting-([^"]+)"/)
  let linked = Set(links.map { String($0.1) })
  let official = Set(officialSources.map(\.lastPathComponent))
  let missing = official.subtracting(linked).sorted()
  let extra = linked.subtracting(official).sorted()
  #expect(
    missing.isEmpty && extra.isEmpty, "Missing Install links: \(missing); extra Install links: \(extra)")
}

@Test func packageExtensionTargetsMatchTheOfficialFolders() async throws {
  struct Package: Decodable {
    struct Target: Decodable, Equatable {
      let name: String
      let path: String?
      let type: String
    }
    let targets: [Target]
  }

  let scratchPath = try scratch()
  defer { try? FileManager.default.removeItem(at: scratchPath) }
  let swift = try #require(Launch.which("swift"))
  let result = try #require(
    try await Launch.capture(
      swift, ["package", "--scratch-path", scratchPath.path, "dump-package"],
      in: repository, limit: .seconds(15)))
  try #require(result.exit.isClean, Comment(rawValue: String(decoding: result.diagnostic, as: UTF8.self)))
  let package = try JSONDecoder().decode(Package.self, from: result.output)
  let targets = package.targets.filter { $0.path?.hasPrefix("Sources/Extensions/") == true }
    .sorted { $0.name < $1.name }
  let expected = officialSources.map { directory in
    let name = directory.lastPathComponent
    return Package.Target(name: name, path: "Sources/Extensions/" + name, type: "executable")
  }
  #expect(targets == expected)
}

/// The official extensions as the catalog ships them (`Scripts/build-app.sh`): each folder's manifest and
/// sources and README with the binary SwiftPM built, assembled once beside the Wicket executable.
let officialExtensions: URL = {
  let fm = FileManager.default
  let folder = testProducts.appending(path: "OfficialExtensions")
  let names = officialSources.map(\.lastPathComponent)
  precondition(
    names.allSatisfy { fm.isExecutableFile(atPath: testProducts.appending(path: $0).path) },
    "Missing official extension executables beside Wicket. Run Scripts/check.sh to build them.")
  for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !names.contains(name) {
    try! fm.removeItem(at: folder.appending(path: name))
  }
  for directory in officialSources {
    let name = directory.lastPathComponent
    let target = folder.appending(path: name)
    try! fm.createDirectory(at: target, withIntermediateDirectories: true)
    // Only what changed: macOS checks a new binary on its first run, which takes 70 ms and more.
    let sources = try! fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
      $0.pathExtension == "swift" || $0.lastPathComponent == "wicket.json"
    }
    let files =
      sources.map { ($0.resolvingSymlinksInPath(), $0.lastPathComponent) }
      + [
        (testProducts.appending(path: name), "main"),
        (repository.appending(path: "docs/extensions/\(name).md"), "README.md"),
      ]
    for (source, file) in files
    where !fm.contentsEqual(atPath: source.path, andPath: target.appending(path: file).path) {
      try? fm.removeItem(at: target.appending(path: file))
      try! fm.copyItem(at: source, to: target.appending(path: file))
    }
  }
  return folder
}()

/// Links each official extension into `folder/extensions`, as installed, beside any folder of that name
/// already there. The shared binaries skip macOS's first-run check.
func linkOfficialExtensions(into folder: URL) {
  let extensions = folder.appending(path: "extensions")
  guard (try? FileManager.default.createDirectory(at: extensions, withIntermediateDirectories: true)) != nil
  else { return }
  for name in try! FileManager.default.contentsOfDirectory(atPath: officialExtensions.path) {
    try? FileManager.default.createSymbolicLink(
      at: extensions.appending(path: name), withDestinationURL: officialExtensions.appending(path: name))
  }
}

func official(_ name: String) throws -> ExtensionCommand {
  let (commands, problems, _) = ExtensionHost.discover(officialExtensions)
  guard let command = commands["extension:" + name] else {
    throw ExtensionFailure(problems["extension:" + name]?.detail ?? "No official \(name)")
  }
  return command
}

func runOfficial(_ name: String, request: ProviderRequest) async throws -> ProviderView {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  return try #require(try await ExtensionRunner(dataDirectory: root).run(official(name), request: request))
}

private let us = ProviderRequest.NumberMarks(decimal: ".", grouping: ",")
private let de = ProviderRequest.NumberMarks(decimal: ",", grouping: ".")

private struct Answer: Equatable {
  let title: String
  let copy: String
}
private func calculatorRow(
  _ input: String, _ locale: ProviderRequest.NumberMarks = us, settings: [String: String]? = nil
) async throws -> Row? {
  var request = ProviderRequest(input: input, locale: locale)
  request.event = .match
  request.settings = try settings?.mapValues(JSONValue.string) ?? official("calculator").settings(nil)
  return try await runOfficial("calculator", request: request).items.first
}

private func calculate(_ input: String, _ locale: ProviderRequest.NumberMarks = us) async throws -> Answer? {
  guard let row = try await calculatorRow(input, locale), row.id == "result"
  else { return nil }
  guard case .copy(let copy, false) = row.actions.first?.kind, row.prominent == true else {
    throw ExtensionFailure("A result is prominent and copies the number")
  }
  return Answer(title: row.title, copy: copy)
}

// MARK: - Calculator

@Test(arguments: [
  ("19.99 * 6", "119.94", "119.94"),
  ("100.5+1", "101.5", "101.5"),
  ("1234.56 + 0", "1,234.56", "1234.56"),
  ("1/3", "≈ 0.33", "0.33"),
  ("=sqrt(10005)", "≈ 100.02", "100.02"),
])
func calculatorAutomaticPrecisionKeepsIntegerDigits(input: String, title: String, copy: String) async throws {
  #expect(try await calculate(input) == .init(title: title, copy: copy))
}

@Test(arguments: [
  ("2+3*4", "14"), ("(2+3)*4", "20"), ("0.1+0.2", "0.3"), (".5 * 8", "4"),
  ("2^3^2", "512"), ("-2^2", "-4"), ("(-2)^2", "4"), ("2^-2", "0.25"),
  ("12 ÷ 3 × 2 − 1", "7"), ("1/3", "≈ 0.33"), ("1000*1000", "1,000,000"), ("12*7", "84"),
  ("555 - 1234", "-679"), ("=555-1234", "-679"), ("11/11-2026", "-2,025"), ("100-12-345", "-257"),
])
func arithmetic(input: String, expected: String) async throws {
  #expect(try await calculate(input)?.title == expected)
}

@Test(arguments: [
  ("200 + 10%", "220"), ("200 - 10%", "180"), ("=10% of 200", "20"), ("50 * 10%", "5"), ("15%", "0.15"),
  ("200*10%", "20"), ("(20+30)%", "0.5"), ("200 + (10%)", "220"), ("10% + 5%", "0.15"),
  ("200 + (10% + 5%)", "200.15"),
  ("(100 + 10%) + 10%", "121"), ("200 + 10% * 2", "200.2"), ("100 / 10%", "1,000"),
  ("200 + -10%", "180"), ("=-10% of 200", "-20"),
  ("30% of 120", "36"), (" −12.5 % OF 80 ", "-10"), (".5% of -200", "-1"),
  ("٣٠% of ١٢٠", "36"), ("=10% of (200 + 50)", "25"),
])
func percentages(input: String, expected: String) async throws {
  #expect(try await calculate(input)?.title == expected)
}

@Test(arguments: [
  ("3,5 * 2", "7", "7"), ("1.234,5 + 0", "1234.5", "1234.5"), ("1,234.5 + 0", "1234.5", "1234.5"),
  ("1,000 + 1", "1001", "2"), ("1.000 + 1", "2", "1001"), ("1,000,000 / 2", "500000", "500000"),
  ("1.000.000 / 2", "500000", "500000"), ("0,500 * 2", "1", "1"), ("1,5 + 1.5", "3", "3"),
  ("10,5%", "0.1", "0.1"), ("1234,500 * 2", "2469", "2469"),
  ("12,5% of 100", "12.5", "12.5"),
])
func decimalMarks(input: String, inUS: String, inGermany: String) async throws {
  #expect(try await calculate(input, us)?.copy == inUS)
  #expect(try await calculate(input, de)?.copy == inGermany.replacingOccurrences(of: ".", with: ","))
}

@Test func resultsUseTheRequestsNumberFormatAndCopyAPlainNumber() async throws {
  #expect(try await calculate("1234.5 * 2", us) == .init(title: "2,469", copy: "2469"))
  #expect(try await calculate("1234,5 * 3", de) == .init(title: "3.703,5", copy: "3703,5"))
  #expect(try await calculate("1 - 1", de) == .init(title: "0", copy: "0"))
  // Any grouping mark, or none, and exact integers written out in full.
  let french = ProviderRequest.NumberMarks(decimal: ",", grouping: "\u{202F}")
  #expect(try await calculate("1234,5 * 2", french) == .init(title: "2\u{202F}469", copy: "2469"))
  #expect(try await calculate("1000 * 1000", .init(decimal: ".", grouping: ""))?.title == "1000000")
  #expect(try await calculate("2^60")?.title == "1,152,921,504,606,846,976")
  #expect(
    try await calculatorRow("1 / 2^20", settings: ["precision": "20"])?.title == "0.00000095367431640625")
  #expect(try await calculate("1\u{202F}234,5 * 2", french)?.copy == "2469")
  let arabic = ProviderRequest.NumberMarks(decimal: "٫", grouping: "٬")
  #expect(try await calculate("١٬٢٣٤٫٥ + 0", arabic) == .init(title: "1٬234٫5", copy: "1234٫5"))
  let lakh = ProviderRequest.NumberMarks(decimal: ".", grouping: ",", secondaryGroupingSize: "2")
  #expect(try official("calculator").manifest.matches("10% of 1,00,000"))
  #expect(try await calculate("10% of 1,00,000", lakh)?.copy == "10000")
  #expect(try await calculate("10% of 1,00,000", us) == nil)
  #expect(try await calculate("10% of 1,000,000", lakh)?.copy == "100000")
  #expect(try await calculate("10% of 1,00,000.5", lakh)?.copy == "10000.05")
  #expect(try await calculate("10% of 1,00,00", lakh) == nil)
  #expect(try await calculate("-12345678.5 + 0", lakh) == .init(title: "-1,23,45,678.5", copy: "-12345678.5"))
}

@Test(arguments: [" ", "\u{00A0}", "\u{202F}"])
func calculatorAcceptsFrenchGroupingSpaces(_ space: String) async throws {
  let french = ProviderRequest.NumberMarks(decimal: ",", grouping: "\u{202F}")
  #expect(
    try await calculate("1\(space)234,50 * 3", french) == .init(title: "3\u{202F}703,5", copy: "3703,5"))
  #expect(try await calculatorRow("1\(space)2+3", french) == nil)
}

@Test(arguments: [
  "123", "hello", "2+", "(2+3", "2+3)", "2..3+1", "sqrt(4)", "2;3",
  "2**3", "2(3+4)", "10 usd", "1 2+3", "1,23,456 + 1", "1.2,3.4 + 1", "1, + 2", "1. + 2", "200 of 10%",
  "10% off 200", "1.234,5,6 * 2", "1/0+",
])
func invalidMath(input: String) async throws {
  #expect(try await calculatorRow(input, us) == nil)
  #expect(try await calculatorRow(input, de) == nil)
}

@Test(arguments: [
  "2024-01-15", "555-1234", "-5", "+5", "−5", "-0", "11.11", "11.11.2026", "11/11/2026", "11-11-2026",
  "1.2.3", "1.2.3-beta", "192.168.1.1", "1,5", "-1,5",
  "+49 30 1234567", "555-123-4567", "(555) 123-4567", "+1 555-123-4567", "+1-555-123-4567",
  "555−1234", "  555−1234  ", "1234-567-890", "0000-99-99", "2026-11-23", "2026-1-5",
  "11-23-26", "+123 (555) 123-4567", "+1555123-4567",
])
func datesVersionsAndPhonesAreNotMath(input: String) async throws {
  #expect(try await calculatorRow(input, us) == nil)
  #expect(try await calculatorRow(input, de) == nil)
}

@Test func boundedInput() async throws {
  #expect(
    try await calculate(String(repeating: "(", count: 100) + "1+2" + String(repeating: ")", count: 100))
      == nil)
  #expect(try await calculate(String(repeating: "-", count: 100) + "2") == nil)
  #expect(try await calculate(String(repeating: "1+", count: 300) + "1") == nil)
  #expect(try await calculatorRow(String(repeating: "١+", count: 171) + "1") == nil)
  #expect(
    try await calculate("=" + String(repeating: "(", count: 64) + "1" + String(repeating: ")", count: 64))?
      .copy == "1")
  #expect(
    try await calculatorRow(
      "=" + String(repeating: "(", count: 65) + "1" + String(repeating: ")", count: 65))?.title
      == "Calculation is too long or nested")
}

@Test func theCalculatorsPatternLetsCalculationsThrough() throws {
  let manifest = try official("calculator").manifest
  for input in [
    "12*7", "200 + 10%", "=10% of 200", "12 ÷ 3 × 2 − 1", "(2+3)*4", "1.234,5 + 0", "15%",
    " =sqrt(9)", "=1e6", "=", "١٬٢٣٤٫٥ + 0", "30% of 120", " −12,5 % OF 80 ", ".5% of -200",
    "٣٠% of ١٢٠", "12,5% of 1\u{202F}000", "10% of 1,234.50",
  ] {
    #expect(manifest.matches(input), "\(input)")
  }
  for input in [
    "", "123", "hello", "saf", "10 km", "10 km in mi", "10 km + 5 mi", "100 usd in eur",
    "100 usd * 3", "what is 2+2", "12 times 7", "sqrt(9)", "1e6+2",
  ] {
    #expect(!manifest.matches(input), "\(input)")
  }
}

@Test(
  .serialized,
  arguments: [
    "30% of", "30% of -", "30% of 12.", "30% off 120", "30% of sales", "30% of 120 USD",
    "30% of120", "30%of 120", "30%% of 120", "30% of 120%", "30% of 120 + 1", "10+20% of 120",
    "30% of 1.2.3", "30% of 1 2", "30% of (120)", "30% of 2026-01-01", "30% of 555-1234", "30% of 1e2",
    "30% of pi",
  ])
func barePercentOfRequiresTwoNumbers(input: String) async throws {
  #expect(try !official("calculator").manifest.matches(input))
  #expect(try await calculatorRow(input) == nil)
}

@Test(arguments: [
  ("=sqrt(9) + 2^3", "11"), ("=abs(-2)", "2"), ("=sqrt(2)", "≈ 1.41"),
  ("=1.5e-2 + 0.5e-2", "0.02"), ("=sin(pi/2) + cos(0)", "≈ 2"), ("=log(100)", "≈ 2"),
  ("=round(2.5) + round(-3.5)", "-2"), ("=mod(5,5; 2)", "1.5"),
  ("=e", "≈ 2.72"), ("=2", "2"),
])
func explicitArithmetic(input: String, expected: String) async throws {
  #expect(try await calculate(input)?.title == expected)
}

@Test func decimalArithmeticFallsBackAndMarksOnlyRoundedOrApproximateResults() async throws {
  #expect(try await calculate("9007199254740992 + 1")?.copy == "9007199254740993")
  #expect(try await calculate("9007199254740993 - 9007199254740992")?.copy == "1")
  #expect(try await calculate("2^126 + 1")?.copy == "85070591730234615865843651857942052865")
  #expect(try await calculate("2^128")?.copy == "340282366920938463463374607431768211456")
  #expect(try await calculate("2^128")?.title.hasPrefix("≈ ") == true)
  #expect(try await calculate("(2^128 - 2^128) + 1") == .init(title: "≈ 1", copy: "1"))
  #expect(try await calculate("1/3", de) == .init(title: "≈ 0,33", copy: "0,33"))
  #expect(try await calculate("1001.225 + 0")?.title == "≈ 1,001.22")
  #expect(try await calculate("1001.235 + 0")?.title == "≈ 1,001.24")
}

@Test func nonterminatingDivisionKeepsDecimalPrecision() async throws {
  let third = "0." + String(repeating: "3", count: 34)
  let row = try #require(try await calculatorRow("=1/3", settings: ["precision": "34"]))
  #expect(row.title == "≈ " + third)
  #expect(row.actions.first == .copy(third))
  #expect(
    try await calculate("=10000000000000000 + 1/3 - 10000000000000000")
      == .init(title: "≈ 0.33", copy: "0.33"))
  #expect(try await calculate("=-(1/3)*3") == .init(title: "≈ -1", copy: "-1"))
  #expect(try await calculate("=3^-2")?.copy == "0.11")
}

@Test(arguments: [
  ("1/0", "Division by zero"), ("0/0", "Division by zero"), ("=mod(1;0)", "Division by zero"),
  ("2^9999", "Result out of range"), ("=1e400", "Result out of range"),
  ("=1e-400", "Result out of range"), ("=1e-200*1e-200", "Result out of range"),
  ("=1/(1e-200*1e-200)", "Result out of range"), ("=1e-200/1e200", "Result out of range"),
  ("=1e-200^2", "Result out of range"),
  ("=sqrt(-1)", "Undefined for this input"), ("=log(0)", "Undefined for this input"),
  ("=2+", "Finish the expression"), ("=1/0)", "Enter a valid expression"),
  ("=30% of", "Finish the expression"),
  ("=10 km", "Use Convert for units and currencies"),
  ("=100 usd * 3", "Use Convert for units and currencies"),
  ("=€50", "Use Convert for units and currencies"),
])
func calculatorStatusesHaveNoCopyAction(input: String, title: String) async throws {
  let row = try #require(try await calculatorRow(input))
  #expect(row.id == "status")
  #expect(row.title == title)
  #expect(row.actions.isEmpty)
}

@Test func calculatorCopyPasteAndContinuationUseTheVisiblePrecision() async throws {
  let comma = try #require(try await calculatorRow("1.234,50 * 3", de, settings: ["precision": "5"]))
  #expect(
    comma.actions == [
      .copy("3703,5"), .copy("3703.5", title: "Copy Machine Number"), .paste("3703,5", title: "Paste Result"),
      .run(Address(extensionName: "", input: "=3703,5"), title: "Use Result"),
    ])
  let dot = try #require(try await calculatorRow("1/3", us))
  #expect(
    dot.actions == [
      .copy("0.33"), .paste("0.33", title: "Paste Result"),
      .run(Address(extensionName: "", input: "=0.33"), title: "Use Result"),
    ])
  let continued = try #require(try await calculatorRow("=1,234 * 2", de, settings: ["precision": "5"]))
  #expect(continued.actions.first == .copy("2,468"))
  #expect(
    try await calculatorRow("=1", de)?.actions.contains(.copy("1", title: "Copy Machine Number")) == true)
}

@Test func calculatorInputAndOutputSettings() async throws {
  let dot = try #require(
    try await calculatorRow("=1.234", de, settings: ["inputFormat": "Dot", "precision": "5"]))
  #expect(dot.actions.first == .copy("1,234"))
  #expect(dot.actions.last == .run(Address(extensionName: "", input: "=1.234"), title: "Use Result"))
  #expect(
    try await calculatorRow("=1,234", us, settings: ["inputFormat": "Comma", "precision": "5"])?.title
      == "1.234")
  #expect(try await calculatorRow("1,225+0", de, settings: ["outputFormat": "Fixed"])?.title == "≈ 1,22")
  #expect(
    try await calculatorRow("=1", us, settings: ["outputFormat": "Fixed", "precision": "-1"])?.title == "1.00"
  )
  #expect(
    try await calculatorRow("=2.5", us, settings: ["outputFormat": "Fixed", "precision": "0"])?.title == "≈ 2"
  )
  #expect(
    try await calculatorRow("=12345", de, settings: ["outputFormat": "Scientific", "precision": "3"])?.title
      == "≈ 1,23e4")
  #expect(try await calculatorRow("=12345", us, settings: ["outputFormat": "Scientific"])?.title == "≈ 1.2e4")
  #expect(try await calculatorRow("=1/3", settings: ["precision": "0"])?.title == "≈ 0")
  #expect(
    try await calculatorRow("=12345", us, settings: ["outputFormat": "Scientific", "precision": "0"])?.title
      == "≈ 1e4")
}

@Test func calculatorPrecisionPickerLoadsOldConfigValues() throws {
  let command = try official("calculator")
  let setting = try #require(command.manifest.settings.first { $0.name == "precision" })
  guard case .field(let field) = setting else { throw ExtensionFailure("Expected a scalar setting") }
  #expect(field.type == .choice && field.options?.map(\.value) == ["0", "1", "2", "3", "4", "5"])
  #expect(command.settings(nil)["precision"] == .string("2"))
  #expect(command.settings(.object("precision", .number(4)))["precision"] == .string("4"))
  #expect(command.settings(.object("precision", .string("5")))["precision"] == .string("5"))
  #expect(command.settings(.object("precision", .number(15)))["precision"] == .string("2"))
  #expect(command.settings(.object("precision", .string("34")))["precision"] == .string("2"))
}

@MainActor @Test func calculatorReturnCopiesAndUseResultContinuesAtTheRoot() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, official: true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  await model.extensions.reload()
  navigator.input = "2+2"
  await navigator.settled()
  let selected = try #require(navigator.selected)
  navigator.run()
  #expect(surface.effects == [.run(.copy("4"), from: selected)])
  #expect(navigator.actions(of: selected).contains(.paste("4", title: "Paste Result")))
  let useResult = try #require(navigator.actions(of: selected).first { $0.title == "Use Result" })
  navigator.runRow(selected, action: useResult)
  await navigator.settled()
  #expect(navigator.command == nil && navigator.input == "=4")
  navigator.input = "=4+1"
  await navigator.settled()
  #expect(navigator.selected?.row.title == "5")
  await model.finish()
}

@MainActor @Test func calculatorTakesFullExpressionsAtTheRootWithEquals() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, official: true)
  let navigator = model.navigator
  await model.extensions.reload()

  for query in ["sqrt(2)", "2026-1-5"] {
    navigator.input = query
    await navigator.settled()
    #expect(!navigator.results.contains { $0.provider == "extension:calculator" })
  }

  navigator.input = "=sqrt(2)"
  await navigator.settled()
  let decimal = ProviderRequest.NumberMarks.current.decimal
  #expect(navigator.command == nil)
  #expect(navigator.results.first?.row.title == "≈ 1\(decimal)41")
  #expect(navigator.results.first?.row.actions.first == .copy("1\(decimal)41"))
  await model.finish()
}

// MARK: - Units

/// Every unit in the root pattern.
@Test(arguments: [
  ("10 km in mi", "6.21 mi"), ("20 c in k", "293.15 K"), ("300 K to f", "80.33 °F"),
  ("2 gal to l", "7.57 l"), ("5 ft to cm", "152.4 cm"), ("16 oz in lb", "1 lb"),
  ("100 kmh in mph", "62.14 mph"), ("1 mm in in", "0.04 in"), ("3 cm to yd", "0.03 yd"),
  ("7 m in ft", "22.97 ft"), ("2.5 km to m", "2500 m"), ("12 in in mm", "304.8 mm"),
  ("1 yd to m", "0.91 m"), ("1 mi in km", "1.61 km"), ("500 g in oz", "17.64 oz"),
  ("2 kg to lb", "4.41 lb"), ("3 oz to g", "85.05 g"), ("1 lb in kg", "0.45 kg"),
  ("250 ml in l", "0.25 l"), ("1.5 l to ml", "1500 ml"), ("1 gal to ml", "3785.41 ml"),
  ("60 mph in kmh", "96.56 kmh"), ("-40 f in c", "-40 °C"), ("0 k to c", "-273.15 °C"),
  ("-3 C in F", "26.6 °F"), (" 1000000 mm in km ", "1 km"), ("123456789 km in mm", "123456789000000 mm"),
  ("10 KM TO MI", "6.21 mi"), ("+1,500.50km to m", "1500500 m"),
  ("1 km/h to mph", "0.62 mph"), ("−10 °C to °F", "14 °F"), (".5km to m", "500 m"),
  ("5 km in miles", "3.11 miles"), ("5km to Miles", "3.11 miles"), ("2 kilometres in feet", "6561.68 feet"),
  ("1 foot to inches", "12 inches"), ("10 pounds in kg", "4.54 kg"), ("3 lbs to grams", "1360.78 grams"),
  ("20 celsius in fahrenheit", "68 °F"), ("1 gallon in liters", "3.79 liters"),
  ("90 min in hours", "1.5 hours"), ("2 hours to minutes", "120 minutes"), ("1500 ms to s", "1.5 s"),
  ("1 hour in seconds", "3600 seconds"), ("1 minute to ms", "60000 ms"),
  ("1 second in milliseconds", "1000 milliseconds"),
  ("30min to h", "0.5 h"),
  ("90 mins in hr", "1.5 hr"), ("2 hrs to mins", "120 mins"), ("30 sec in ms", "30000 ms"),
  ("1500 ms to secs", "1.5 secs"),
])
func unitsConvert(input: String, expected: String) async throws {
  let view = try await runOfficial("units", request: ProviderRequest(input: input, locale: us))
  #expect(view.items.map(\.title) == [expected])
  let number = String(expected.prefix { $0 != " " })
  #expect(view.items.first?.actions == [.copy(number)])
  #expect(view.items.first?.subtitle == "Copy value")
}

/// With a decimal comma, the root's pattern takes `1,5 km in mi` and the result shows and copies with the
/// comma; a point still reads as a decimal.
@Test(arguments: [("1,5 km in mi", "0,93 mi"), ("2.5 km to m", "2500 m"), ("-0,5 c in f", "31,1 °F")])
func unitsReadAndWriteTheDecimalComma(input: String, expected: String) async throws {
  let units = try official("units")
  #expect(units.manifest.matches(input))
  let view = try await runOfficial("units", request: ProviderRequest(input: input, locale: de))
  #expect(view.items.map(\.title) == [expected])
  #expect(view.items.first?.actions == [.copy(String(expected.prefix { $0 != " " }))])
}

@Test(arguments: [" ", "\u{00A0}", "\u{202F}"])
func unitsAcceptFrenchGroupingSpaces(_ space: String) async throws {
  let french = ProviderRequest.NumberMarks(decimal: ",", grouping: "\u{202F}")
  let input = "1\(space)000 km to m"
  #expect(try official("units").manifest.matches(input))
  let view = try await runOfficial("units", request: ProviderRequest(input: input, locale: french))
  #expect(view.items.map(\.title) == ["1000000 m"])
  #expect(view.items.first?.actions == [.copy("1000000")])
  let invalid = try await runOfficial(
    "units", request: ProviderRequest(input: "1\(space)00 km to m", locale: french))
  #expect(invalid.items.isEmpty)
}

@Test(arguments: [
  "10 km", "10 km in kg", "1\(String(repeating: "0", count: 400)) km in mm",
  "1e5 km in mi", "abc", "10 km in", "10 km to frogs", "10 km + 5 mi",
  "90 min", "90 m in hours", "2 hours to m", "1500 ms in metres",
])
func unitsWithoutAResultGiveNoRow(input: String) async throws {
  let view = try await runOfficial("units", request: ProviderRequest(input: input, locale: us))
  #expect(view.items.isEmpty)
}

@Test func localeNumberMarksSendNoSeparatorWhenGroupingIsOff() {
  let posix = ProviderRequest.NumberMarks.localized(Locale(identifier: "en_US_POSIX"))
  #expect(posix.grouping == "" && posix.decimal == ".")
  let indian = ProviderRequest.NumberMarks.localized(Locale(identifier: "en_IN"))
  #expect(indian.grouping == "," && indian.groupingSize == "3" && indian.secondaryGroupingSize == "2")
}
