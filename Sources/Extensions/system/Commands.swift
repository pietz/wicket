import Foundation

struct SystemRequest: Decodable {
  var input = ""
  var submitted = false
  var action: String? = nil
  var rootMatch: Bool? = nil
}

struct EjectDisk: Equatable {
  var device: String
  var volumes: [String]

  var name: String { volumes.joined(separator: ", ") }
}

struct SystemActions {
  var sleep: (Bool) -> Bool
  var toggleMute: () -> String?
  var disks: () -> [EjectDisk]?
  var eject: ([EjectDisk]) -> [String: String]
  var showsHiddenFiles: () -> Bool
  var setHiddenFiles: (Bool) -> String?
}

typealias SystemView = [String: Any]

func answer(
  _ request: SystemRequest, using system: SystemActions, staticRows: () throws -> [SystemView] = manifestItems
) throws -> SystemView? {
  if request.rootMatch == true { return ["items": [hiddenFiles(using: system)]] }
  switch request.submitted ? request.action : nil {
  case "sleep":
    return system.sleep(false) ? nil : failure("Could not put this Mac to sleep.")
  case "sleep-displays":
    return system.sleep(true) ? nil : failure("Could not put the displays to sleep.")
  case "toggle-mute":
    return system.toggleMute().map(failure)
  case "show-hidden-files":
    return system.setHiddenFiles(true).map(failure)
  case "hide-hidden-files":
    return system.setHiddenFiles(false).map(failure)
  case "eject":
    return eject(using: system)
  default:
    return ["items": commandRows(try staticRows(), input: request.input, using: system)]
  }
}

private func manifestItems() throws -> [SystemView] {
  // The host indexes these same static commands for root search and hotkeys.
  let data = try Data(contentsOf: URL(filePath: "wicket.json"))
  let manifest = try JSONSerialization.jsonObject(with: data) as? SystemView
  return manifest?["items"] as? [SystemView] ?? []
}

private func commandRows(_ staticRows: [SystemView], input: String, using system: SystemActions)
  -> [SystemView]
{
  let rows = [hiddenFiles(using: system)] + staticRows
  let words = input.split(whereSeparator: \.isWhitespace)
  return rows.filter { row in
    let names = [row["title"] as? String ?? ""] + (row["keywords"] as? [String] ?? [])
    return words.allSatisfy { word in names.contains { $0.localizedStandardContains(String(word)) } }
  }
}

private func hiddenFiles(using system: SystemActions) -> SystemView {
  let shown = system.showsHiddenFiles()
  let title = shown ? "Hide Hidden Files" : "Show Hidden Files"
  return [
    "id": "hidden-files", "title": title,
    "subtitle": shown ? "Showing now · relaunches Finder" : "Hidden now · relaunches Finder",
    "icon": shown ? "eye.slash" : "eye",
    "keywords": ["finder", "dotfiles", "show hidden files", "hide hidden files"],
    "actions": [
      [
        "type": "run", "title": title, "action": shown ? "hide-hidden-files" : "show-hidden-files",
        "hidden": true,
      ]
    ],
  ]
}

private func statusRow(_ id: String, _ title: String, icon: String, subtitle: String? = nil) -> SystemView {
  var row: SystemView = ["id": id, "title": title, "icon": icon, "actions": []]
  row["subtitle"] = subtitle
  return row
}

private func failure(_ title: String) -> SystemView {
  ["items": [statusRow("failed", title, icon: "exclamationmark.triangle")]]
}

private func eject(using system: SystemActions) -> SystemView {
  guard let disks = system.disks() else { return failure("Could not read mounted disks.") }
  guard !disks.isEmpty else { return ["items": [statusRow("empty", "No disks to eject", icon: "eject")]] }
  let errors = system.eject(disks)
  return [
    "items": disks.map { disk in
      let error = errors[disk.device]
      return statusRow(
        disk.device, disk.name, icon: error == nil ? "checkmark.circle" : "exclamationmark.triangle",
        subtitle: error ?? "Ejected")
    }
  ]
}
