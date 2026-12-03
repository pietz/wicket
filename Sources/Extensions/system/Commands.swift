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
  var image = false

  var name: String { volumes.joined(separator: ", ") }
}

struct SystemActions {
  var sleep: (Bool) -> Bool
  var toggleMute: () -> String?
  var disks: (DispatchTime) -> [EjectDisk]?
  var eject: ([EjectDisk], DispatchTime) -> [String: String]
  var showsHiddenFiles: () -> Bool
  var setHiddenFiles: (Bool) -> String?
}

typealias SystemView = [String: Any]

func answer(_ request: SystemRequest, using system: SystemActions) -> SystemView? {
  if request.rootMatch == true { return ["items": [hiddenFiles(request.input, using: system)]] }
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
    return nil
  }
}

private func hiddenFiles(_ input: String, using system: SystemActions) -> SystemView {
  let shown = system.showsHiddenFiles()
  let verb = input.split(whereSeparator: \.isWhitespace).first?.lowercased()
  if (verb == "show" && shown) || (verb == "hide" && !shown) {
    return statusRow(
      "hidden-files", shown ? "Hidden files are already visible" : "Hidden files are already hidden",
      icon: shown ? "eye" : "eye.slash")
  }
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
  // Leave two seconds for the reply before Wicket stops the extension.
  let deadline = DispatchTime.now() + .seconds(8)
  guard let disks = system.disks(deadline) else {
    return failure(DispatchTime.now() >= deadline ? "Disk scan timed out." : "Could not read mounted disks.")
  }
  guard !disks.isEmpty else { return ["items": [statusRow("empty", "No disks to eject", icon: "eject")]] }
  let errors = system.eject(disks, deadline)
  return [
    "items": disks.map { disk in
      let error = errors[disk.device]
      return statusRow(
        disk.device, disk.name, icon: error == nil ? "checkmark.circle" : "exclamationmark.triangle",
        subtitle: error ?? "Ejected")
    }
  ]
}
