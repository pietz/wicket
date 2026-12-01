import Foundation

private struct Request: Decodable {
  struct Settings: Decodable {
    let links: [[String: String]]?
    let searches: [[String: String]]?
  }

  let fields: [String: String]
  let input: String
  let action: String?
  let submitted: Bool
  let settings: Settings?
}

private func status(_ message: String) -> String {
  #"{"items":[{"id":"status","title":\#(quoted(message)),"actions":[]}]}"#
}

@MainActor private func answer(_ request: Request) async -> String? {
  let fields = request.fields
  let query = fields["query"] ?? request.input
  let data = ProcessInfo.processInfo.environment["WICKET_DATA_DIR"].flatMap {
    $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory)
  }
  defer {
    if request.submitted, let data {
      reuseCachedFavicons(for: request.settings?.links ?? [], list: "links", in: data)
      reuseCachedFavicons(for: request.settings?.searches ?? [], list: "searches", in: data)
    }
  }

  if request.action == "refresh-icon" {
    if request.submitted, let data, let url = fields["url"].flatMap(URL.init(string:)) {
      await cacheFavicon(for: url, in: data)
    }
    return nil
  }
  guard request.action == nil || request.action == "open-link", let template = fields["template"] else {
    return status("Choose a quicklink to open.")
  }
  guard let destination = SearchURL(template) else {
    return status(SearchURL.invalidTemplate)
  }
  guard request.submitted, !destination.needsQuery || !query.allSatisfy(\.isWhitespace) else {
    return status(destination.needsQuery ? "Enter a search query." : "Press Return to open the link.")
  }
  guard let url = destination.url(for: query) else {
    return status("This query cannot be used in the link's URL.")
  }
  do {
    try await openLink(url, bundleID: fields["bundleID"])
    if let data, request.action == "open-link" { await cacheFavicon(for: url, in: data) }
    return nil
  } catch {
    return status(error.localizedDescription)
  }
}

if let request = try? JSONDecoder().decode(
  Request.self, from: FileHandle.standardInput.readDataToEndOfFile()),
  let view = await answer(request)
{
  print(view)
}
