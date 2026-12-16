import Foundation
import Testing

@testable import WicketApp
@testable import weather

private let berlin =
  #"{"results":[{"name":"Berlin","country":"Germany","latitude":52.52,"longitude":13.41}]}"#
private let forecast = #"""
  {
    "timezone":"Europe/Berlin","utc_offset_seconds":3600,
    "current":{"time":1795558500,"temperature_2m":12.4,"apparent_temperature":9.8,
      "weather_code":2,"wind_speed_10m":13.7,"is_day":1},
    "daily":{"time":[1795474800,1795561200,1795647600,1795734000,1795820400],
      "temperature_2m_max":[15,14,13,12,11],"temperature_2m_min":[8,7,6,5,4],
      "weather_code":[2,3,61,71,95]},
    "hourly":{"time":[1795557600,1795561200,1795564800,1795568400,1795572000,1795575600,1795579200,
      1795582800,1795586400,1795590000,1795593600,1795597200,1795600800],
      "temperature_2m":[9,8,7,7,6,6,6,7,7,8,9,10,11],
      "weather_code":[0,3,61,2,3,0,1,2,2,3,2,0,1],
      "precipitation_probability":[0,20,50,19,15,null,10,50,45,0,0,20,0],
      "is_day":[0,0,0,0,0,0,0,0,0,1,1,1,1]}
  }
  """#

private func view(
  _ input: String, fields: [String: String] = [:], submitted: Bool = false,
  action: String? = nil, root: Bool = false, settings: [String: String] = [:],
  cacheDirectory: URL? = nil, fetch: @escaping (URL) async throws -> Data
) async throws -> ProviderView {
  var request = ProviderRequest(input: input, fields: fields, action: submitted ? action ?? "submit" : nil)
  request.event = root ? .match : request.event
  request.settings = settings.mapValues(JSONValue.string)
  let bytes = try Array(JSONEncoder().encode(request))
  var position = 0
  let output = await weatherView(
    weather.JSON.read(bytes, &position), cacheDirectory: cacheDirectory, fetch: fetch)
  return try JSONDecoder().decode(ProviderView.self, from: Data(output.utf8))
}

private func weatherFixture(
  city: String = "Berlin", fahrenheit: Bool = false, place: String = berlin
) -> (URL) throws -> Data {
  { url in
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "https")
    let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
    if components.host == "geocoding-api.open-meteo.com" {
      #expect(components.path == "/v1/search")
      #expect(query["name"] == city)
      if city.contains("+") { #expect(components.percentEncodedQuery?.contains("%2B") == true) }
      return Data(place.utf8)
    }

    #expect(components.host == "api.open-meteo.com" && components.path == "/v1/forecast")
    #expect(query["latitude"] == "52.52" && query["longitude"] == "13.41")
    #expect(query["temperature_unit"] == (fahrenheit ? "fahrenheit" : "celsius"))
    #expect(query["timezone"] == "auto")
    #expect(query["timeformat"] == "unixtime")
    #expect(query["forecast_days"] == "5")
    #expect(query["hourly"] == "temperature_2m,weather_code,precipitation_probability,is_day")
    #expect(query["forecast_hours"] == "13")
    let response = fahrenheit ? forecast.replacingOccurrences(of: "12.4", with: "54.3") : forecast
    return Data(response.utf8)
  }
}

@Test func weatherRootKeywordFillsCityAndWaitsForSubmission() throws {
  let command = try official("weather")
  #expect(command.manifest.mode == .submit)
  let result = Ranking.compose(
    query: SearchQuery("weather Berlin"), names: [], patterns: [:],
    extensions: [command.id: command.manifest],
    problems: [:], usage: UsageStore())
  let row = try #require(result.results.first)
  #expect(row.provider == command.id && row.row.title == "Weather")
  #expect(row.keywordArgument?.field == "city" && row.keywordArgument?.text == "Berlin")
  for input in ["weather Berlin", "weather in Berlin", "  WEATHER  In Salah"] {
    #expect(command.manifest.matches(input))
  }
  for input in ["weather", "weather  ", "weather in", " WEATHER   IN  ", "tomorrow weather Berlin"] {
    #expect(!command.manifest.matches(input))
  }
}

@Test(arguments: [
  (0, "Clear", "sun.max.fill"), (1, "Mostly clear", "cloud.sun.fill"), (2, "Partly cloudy", "cloud.sun.fill"),
  (3, "Overcast", "cloud.fill"), (45, "Fog", "cloud.fog.fill"), (48, "Fog", "cloud.fog.fill"),
  (53, "Drizzle", "cloud.drizzle.fill"), (57, "Freezing drizzle", "cloud.sleet.fill"),
  (61, "Rain", "cloud.rain.fill"), (65, "Heavy rain", "cloud.heavyrain.fill"),
  (67, "Freezing rain", "cloud.sleet.fill"), (77, "Snow", "snowflake"),
  (82, "Rain showers", "cloud.rain.fill"), (86, "Snow showers", "cloud.snow.fill"),
  (95, "Thunderstorm", "cloud.bolt.fill"), (97, "Heavy thunderstorm", "cloud.bolt.fill"),
  (99, "Thunderstorm with hail", "cloud.bolt.rain.fill"),
  (255, "Conditions unavailable", "cloud.fill"),
])
func weatherConditionsUseWMOCodes(_ code: Int, _ title: String, _ icon: String) {
  #expect(condition(code).title == title)
  #expect(condition(code).tileIcon == icon)
  #expect(condition(0, night: true).tileIcon == "moon.stars.fill")
  #expect(condition(2, night: true).tileIcon == "cloud.moon.fill")
}

@Test(arguments: [false, true])
func weatherForecastRendersTilesAndUpcomingLocalHours(_ fahrenheit: Bool) async throws {
  let settings = fahrenheit ? ["units": "Fahrenheit"] : [:]
  let result = try await view(
    "Berlin", submitted: true, settings: settings, fetch: weatherFixture(fahrenheit: fahrenheit))
  let body = try #require(result.body)
  #expect(result.items.isEmpty)
  let page = Page(body: body, owner: .answer)
  guard case .tile(let summary)? = page.blocks.first else {
    Issue.record("Missing summary")
    return
  }
  #expect(summary.summary && summary.value == (fahrenheit ? "54°" : "12°"))
  #expect(summary.title == "Partly cloudy")
  #expect(page.blocks == Page(body: body, owner: .command("weather")).blocks)
  #expect(body.contains("Berlin, Germany · H 15° L 8° · Feels like 10° · Wind 14 km/h"))
  let columns = body.components(separatedBy: "<columns>")
  #expect(columns.count == 3)
  #expect(columns.dropFirst().map { $0.components(separatedBy: "<tile ").count - 1 } == [6, 5])
  let hours = body.matches(of: #/<tile label="([0-9]{2}:[0-9]{2})"/#).map { String($0.1) }
  #expect(hours == ["00:00", "02:00", "04:00", "06:00", "08:00", "10:00"])
  #expect(body.contains(#"<tile label="00:00" icon="cloud.fill" title="8°" subtitle="20%"/>"#))
  #expect(body.contains(#"<tile label="02:00" icon="cloud.moon.fill" title="7°"/>"#))
  #expect(body.contains(#"<tile label="06:00" icon="cloud.moon.fill" title="7°" subtitle="50%"/>"#))
  #expect(body.contains(#"<tile label="Tue" icon="cloud.sun.fill" title="↑15° ↓8°"/>"#))
  #expect(body.hasSuffix("</columns>"))
  #expect(!body.contains("23:00"))
  #expect(result.actions.first?.label == "Copy forecast")
  #expect(
    result.actions.last == .open(URL(string: "https://open-meteo.com/")!, title: "Weather data by Open-Meteo")
  )
  guard case .copy(let text, false)? = result.actions.first?.kind else {
    Issue.record("Expected Copy forecast to copy plain text")
    return
  }
  #expect(text.contains("Sat · Thunderstorm · H: 11° L: 4°"))
  #expect(text.contains("00:00 · Overcast · 8° · 20% precipitation"))
  #expect(text.contains("Wind 14 km/h"))
  #expect(!text.contains("<tile"))
}

func seedRecordedWeather(in directory: URL) async throws {
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let fixture = try #require(
    Bundle.module.url(
      forResource: "weather-berlin-forecast", withExtension: "json", subdirectory: "Fixtures"))
  let response = try Data(contentsOf: fixture)
  let weather = try await view("weather Berlin", root: true, cacheDirectory: directory) { url in
    url.host == "api.open-meteo.com" ? response : try weatherFixture()(url)
  }
  try #require(weather.items.first?.title == "Berlin · 3°C, overcast")
}

@Test func weatherUsesDefaultCityAndHonorsSubmittedRunFields() async throws {
  for submitted in [false, true] {
    let defaultCity = try await view(
      "", submitted: submitted, settings: ["defaultCity": " Berlin "], fetch: weatherFixture())
    #expect(defaultCity.body?.contains("Berlin, Germany") == true)
  }

  let city = "Baden + A&B"
  let run = try await view(
    "ignored", fields: ["city": city], submitted: true, action: "submit",
    settings: ["defaultCity": "Ignored"], fetch: weatherFixture(city: city))
  #expect(run.body?.contains("Berlin, Germany") == true)
}

@MainActor @Test(arguments: [true, false])
func openingWeatherShowsTheDefaultForecastWithAnEmptyCity(_ hotkey: Bool) async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let runner = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
  try await seedRecordedWeather(in: runner.dataDirectory(for: "extension:weather"))
  let model = LauncherModel.testing(in: folder, official: true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  surface.shown = !hotkey
  navigator.surface = surface
  model.store.update { $0.extensions["weather"] = .object("defaultCity", .string("Berlin")) }
  await model.extensions.reload()

  if hotkey {
    model.press(HotkeyTarget(target: "extension:weather"))
    #expect(surface.shows == 1)
  } else {
    navigator.input = "weather"
    await navigator.settled()
    try #require(navigator.selected?.provider == "extension:weather")
    try #require(model.activateReturn())
  }
  await navigator.settled()
  #expect(navigator.command?.id == "extension:weather" && navigator.input.isEmpty)
  let blocks = try #require(navigator.page).blocks
  #expect(blocks.contains { $0.renderedText.contains("Berlin, Germany") })
  #expect(blocks.contains(.heading(3, "Next days")))

  let turn = navigator.command?.turn
  navigator.input = "Paris"
  await navigator.settled()
  #expect(navigator.page?.blocks == blocks && navigator.command?.turn == turn)

  model.press(HotkeyTarget(target: "extension:weather"))
  await navigator.settled()
  #expect(navigator.page?.blocks == blocks && navigator.input.isEmpty)
}

@Test func weatherUsesLiteralInSalahWhenItMatches() async throws {
  let inSalah = berlin.replacingOccurrences(of: "Berlin", with: "In Salah")
    .replacingOccurrences(of: "Germany", with: "Algeria")
  let result = try await view(
    "In Salah", submitted: true, fetch: weatherFixture(city: "In Salah", place: inSalah))
  #expect(result.body?.contains("In Salah, Algeria") == true)
}

@Test func weatherRetriesInBerlinWithoutInAfterAnEmptySearch() async throws {
  var lookups: [String] = []
  let result = try await view("in Berlin", submitted: true) { url in
    if url.host == "geocoding-api.open-meteo.com" {
      let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
      let name = try #require(components.queryItems?.first { $0.name == "name" }?.value)
      lookups.append(name)
      if name == "in Berlin" { return Data("{}".utf8) }
    }
    return try weatherFixture()(url)
  }
  #expect(lookups == ["in Berlin", "Berlin"])
  #expect(result.body?.contains("Berlin, Germany") == true)
}

@Test func weatherPlaceNamesStayLiteralInForecasts() async throws {
  let place = #"""
    {"results":[{"name":"**Town**\n<row title='hi' copy='test'/> \"/><row title=\"trap\" copy=\"hidden\"/>","latitude":52.52,"longitude":13.41}]}
    """#
  let result = try await view("Berlin", submitted: true, fetch: weatherFixture(place: place))
  let page = Page(body: try #require(result.body))
  #expect(page.targets.isEmpty)
  let text = page.blocks.map(\.renderedText).joined()
  #expect(text.contains("**Town**") && text.contains("<row"))
}

@Test func weatherRootFetchesImmediatelyAndOffersTheForecast() async throws {
  let start = ContinuousClock.now
  let result = try await view("weather Berl", root: true) { url in
    #expect(ContinuousClock.now - start < .milliseconds(400))
    return try weatherFixture(city: "Berl")(url)
  }
  #expect(result.body == nil && result.items.count == 1)
  let row = try #require(result.items.first)
  #expect(row.title == "Berlin · 12°C, partly cloudy" && row.subtitle == "H: 15° L: 8°")
  #expect(row.prominent == true && row.icon == "cloud.sun")
  #expect(
    row.metrics == [
      .init(label: "Feels like", value: "10°", icon: "thermometer.medium"),
      .init(label: "Wind", value: "14 km/h", icon: "wind"),
    ])
  #expect(row.actions == [.run(Address(fields: ["city": "Berl"], action: "submit"), title: "Show Forecast")])
}

@Test func weatherCachesNormalizedQueriesAndReusesForecastsForTheSamePlace() async throws {
  let cache = try scratch()
  defer { try? FileManager.default.removeItem(at: cache) }
  let first = try await view(
    "weather Berl", root: true, cacheDirectory: cache, fetch: weatherFixture(city: "Berl"))
  #expect(first.items.count == 1)

  for city in ["Berli", "Berlin"] {
    let nearby = berlin.replacingOccurrences(of: "52.52", with: "52.52001")
    let result = try await view("weather \(city)", root: true, cacheDirectory: cache) { url in
      guard url.host == "geocoding-api.open-meteo.com" else { return try unexpectedFetch(url) }
      return try weatherFixture(city: city, place: nearby)(url)
    }
    #expect(result.items.count == 1)
  }
  for city in ["BERLIN", "berli", "Berl"] {
    let cached = try await view("weather \(city)", root: true, cacheDirectory: cache, fetch: unexpectedFetch)
    #expect(cached.items.first?.title == first.items.first?.title)
  }
  let command = try await view("Berlin", submitted: true, cacheDirectory: cache, fetch: unexpectedFetch)
  #expect(command.body?.contains("Next hours") == true)
}

@Test func weatherCacheKeepsOnlyThe50MostRecentEntries() async throws {
  let directory = try scratch()
  defer { try? FileManager.default.removeItem(at: directory) }
  let cache = WeatherCache<String>(file: directory.appending(path: "test.json"))
  for index in 0...50 {
    let key = String(index)
    _ = try await cache.value(for: key) { key }
  }
  #expect(try await cache.value(for: "1") { "miss" } == "1")
  #expect(try await cache.value(for: "50") { "miss" } == "50")
  #expect(try await cache.value(for: "0") { "miss" } == "miss")
}

@Test(arguments: ["B", "Be", "Ber", "B e r", "in", "in B", "IN B e r"])
func weatherRootSkipsShortCityNames(_ city: String) async throws {
  let root = try await view(
    "weather \(city)", root: true, settings: ["defaultCity": "Berlin"], fetch: unexpectedFetch)
  #expect(root == ProviderView())
}

@Test func weatherRootIsSilentOnUnknownCitiesAndNetworkFailures() async throws {
  let cache = try scratch()
  defer { try? FileManager.default.removeItem(at: cache) }
  let unknown = try await view("weather Nowhere", root: true, cacheDirectory: cache) { url in
    #expect(url.host == "geocoding-api.open-meteo.com", "Forecast must follow a successful geocode")
    return Data("{}".utf8)
  }
  #expect(unknown == ProviderView())
  let cached = try await view("weather nowhere", root: true, cacheDirectory: cache, fetch: unexpectedFetch)
  #expect(cached == ProviderView())
  let unavailable = try await view("weather Berlin", root: true) { _ in throw URLError(.timedOut) }
  #expect(unavailable.items.isEmpty && unavailable.body == nil && unavailable.diagnostic == .timeout)
}

private func unexpectedFetch(_ url: URL) throws -> Data {
  Issue.record("Unexpected Weather API request to \(url.host ?? "unknown host")")
  throw URLError(.badURL)
}

@Test func weatherUnsubmittedCommandEditsSkipBothAPIs() async throws {
  let settings = ["defaultCity": "Berlin"]
  for prefix in ["B", "Be", "Ber", "Berlin"] {
    let typed = try await view(prefix, settings: settings, fetch: unexpectedFetch)
    #expect(typed.body == "Press Return for the forecast")
  }
  let noInput = try await view("", settings: ["defaultCity": "  "], fetch: unexpectedFetch)
  #expect(noInput.body == "Type a city, or set Default city in Settings")
  let noDefault = try await view("   ", submitted: true, fetch: unexpectedFetch)
  #expect(noDefault.body == "Type a city, or set Default city in Settings")
}

@Test func weatherShowsShortMessagesOnUnknownCitiesAndNetworkFailures() async throws {
  let unknown = try await view("Nowhere", submitted: true) { url in
    #expect(url.host == "geocoding-api.open-meteo.com", "Forecast must follow a successful geocode")
    return Data("{}".utf8)
  }
  #expect(unknown.body == "City not found")

  let unavailable = try await view("Berlin", submitted: true) { url in
    if url.host == "geocoding-api.open-meteo.com" { return Data(berlin.utf8) }
    throw URLError(.timedOut)
  }
  #expect(unavailable.body == "Weather unavailable. Try again.")
}

@Test func weatherSendsTheCityWithSingleSpacesAndKeepsTheTypedKeywordArgument() async throws {
  let cache = try scratch()
  defer { try? FileManager.default.removeItem(at: cache) }
  let doubled = try await view(
    "weather New  York ", root: true, cacheDirectory: cache, fetch: weatherFixture(city: "New York"))
  let row = try #require(doubled.items.first)
  // The keyword row carries the argument as typed; the same request lets this row replace it.
  #expect(
    row.actions == [.run(Address(fields: ["city": "New  York "], action: "submit"), title: "Show Forecast")])
}
