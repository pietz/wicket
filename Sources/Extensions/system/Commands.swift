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
  var isMuted: () -> Bool?
  var setMuted: (Bool) -> MuteChange
  var disks: (DispatchTime) -> [EjectDisk]?
  var eject: ([EjectDisk], DispatchTime) -> [String: String]
  var showsHiddenFiles: () -> Bool
  var setHiddenFiles: (Bool) -> String?
}

enum MuteChange {
  case changed, unchanged
  case failed(String)
}

let unsupportedMute = "The current audio output does not support mute control."

typealias SystemView = [String: Any]

func answer(_ request: SystemRequest, using system: SystemActions) -> SystemView? {
  if request.rootMatch == true {
    let words = request.input.lowercased().split(whereSeparator: \.isWhitespace)
    guard let first = words.first else { return nil }
    switch first {
    case "show", "hide", "hidden", "dotfiles":
      return ["items": [hiddenFiles(first, using: system)]]
    default:
      return ["items": [audio(words, using: system)]]
    }
  }
  switch request.submitted ? request.action : nil {
  case "sleep":
    return system.sleep(false) ? nil : failure("Could not put this Mac to sleep.")
  case "sleep-displays":
    return system.sleep(true) ? nil : failure("Could not put the displays to sleep.")
  case "mute", "unmute":
    let mute = request.action == "mute"
    switch system.setMuted(mute) {
    case .changed: return nil
    case .unchanged: return ["items": [alreadyMuted(mute)]]
    case .failed(let reason): return failure(reason)
    }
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

private func audio(_ words: [Substring], using system: SystemActions) -> SystemView {
  guard let muted = system.isMuted() else {
    return statusRow("audio-mute", unsupportedMute, icon: "exclamationmark.triangle")
  }
  let requestedAction = words.count == 2 ? words.first : nil
  if requestedAction == (muted ? "mute" : "unmute") { return alreadyMuted(muted) }
  let title = muted ? "Unmute Audio" : "Mute Audio"
  return [
    "id": "audio-mute", "title": title, "icon": muted ? "speaker.wave.2" : "speaker.slash",
    "actions": [
      ["type": "run", "title": title, "action": muted ? "unmute" : "mute", "hidden": true]
    ],
  ]
}

private func alreadyMuted(_ muted: Bool) -> SystemView {
  statusRow(
    "audio-mute", muted ? "Audio is already muted" : "Audio is already unmuted",
    icon: muted ? "speaker.slash" : "speaker.wave.2")
}

private func hiddenFiles(_ verb: Substring, using system: SystemActions) -> SystemView {
  let shown = system.showsHiddenFiles()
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
