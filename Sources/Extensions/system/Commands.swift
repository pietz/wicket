import Foundation

struct SystemRequest: Decodable {
  var input = ""
  var event = "view"
  var action: String? = nil
}

struct EjectDisk: Equatable {
  var device: String
  var volumes: [String]
  var image = false

  var name: String { volumes.joined(separator: ", ") }
}

struct SystemActions {
  var sleep: (Bool) -> Bool
  var isMuted: () -> Bool?
  var setMuted: (Bool) -> String?
  var disks: (DispatchTime) -> [EjectDisk]?
  var eject: ([EjectDisk], DispatchTime) -> [String: String]
  var showsHiddenFiles: () -> Bool
  var setHiddenFiles: (Bool) -> String?
}

let unsupportedMute = "The current audio output does not support mute control."

typealias SystemView = [String: Any]

func answer(_ request: SystemRequest, using system: SystemActions) -> SystemView? {
  if request.event == "match" {
    guard let first = request.input.lowercased().split(maxSplits: 1, whereSeparator: \.isWhitespace).first
    else { return ["items": []] }
    switch first {
    case "show", "hide", "hidden", "dotfiles":
      return ["items": [hiddenFiles(using: system)]]
    default:
      return ["items": [audio(using: system)]]
    }
  }
  switch request.event == "action" ? request.action : nil {
  case "sleep":
    return system.sleep(false) ? nil : failure("Could not put this Mac to sleep.")
  case "sleep-displays":
    return system.sleep(true) ? nil : failure("Could not put the displays to sleep.")
  case "mute", "unmute":
    return system.setMuted(request.action == "mute").map(failure)
  case "show-hidden-files":
    return system.setHiddenFiles(true).map(failure)
  case "hide-hidden-files":
    return system.setHiddenFiles(false).map(failure)
  case "eject":
    return eject(using: system)
  default:
    guard request.event == "action" else { return ["items": []] }
    return ["items": [statusRow("failed", "Unknown System action.", icon: "exclamationmark.triangle")]]
  }
}

private func audio(using system: SystemActions) -> SystemView {
  guard let muted = system.isMuted() else {
    return statusRow("audio-mute", unsupportedMute, icon: "exclamationmark.triangle")
  }
  let title = muted ? "Unmute Audio" : "Mute Audio"
  return [
    "id": "audio-mute", "title": title, "icon": muted ? "speaker.wave.2" : "speaker.slash",
    "actions": [
      ["type": "run", "title": title, "action": muted ? "unmute" : "mute", "background": true]
    ],
  ]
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
        "background": true,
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
  ["diagnostic": "systemAction", "items": [statusRow("failed", title, icon: "exclamationmark.triangle")]]
}

private func eject(using system: SystemActions) -> SystemView {
  // Leave two seconds for the reply before Wicket stops the extension.
  let deadline = DispatchTime.now() + .seconds(8)
  guard let disks = system.disks(deadline) else {
    let expired = DispatchTime.now() >= deadline
    var view = failure(expired ? "Disk scan timed out." : "Could not read mounted disks.")
    view["diagnostic"] = expired ? "timeout" : "diskScan"
    return view
  }
  guard !disks.isEmpty else { return ["items": [statusRow("empty", "No disks to eject", icon: "eject")]] }
  let errors = system.eject(disks, deadline)
  var view: SystemView = [
    "items": disks.map { disk in
      let error = errors[disk.device]
      return statusRow(
        disk.device, disk.name, icon: error == nil ? "checkmark.circle" : "exclamationmark.triangle",
        subtitle: error ?? "Ejected")
    }
  ]
  if !errors.isEmpty { view["diagnostic"] = "eject" }
  return view
}
