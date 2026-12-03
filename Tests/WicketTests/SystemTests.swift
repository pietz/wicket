import Foundation
import Testing

@testable import WicketApp
@testable import system

private func fakeSystem() -> SystemActions {
  SystemActions(
    sleep: { _ in
      Issue.record("Unexpected sleep")
      return false
    },
    toggleMute: {
      Issue.record("Unexpected mute")
      return nil
    },
    disks: { _ in
      Issue.record("Unexpected disk scan")
      return []
    },
    eject: { _, _ in
      Issue.record("Unexpected eject")
      return [:]
    },
    showsHiddenFiles: { false },
    setHiddenFiles: { _ in
      Issue.record("Unexpected Finder change")
      return nil
    })
}

@Test(arguments: [
  "sleep", "sleep-displays", "toggle-mute", "eject", "show-hidden-files", "hide-hidden-files",
])
func systemEffectsRequireSubmissionAndTheExactAction(_ action: String) {
  for request in [
    SystemRequest(action: action),
    SystemRequest(submitted: true, action: action, rootMatch: true),
    SystemRequest(submitted: true, action: action + "-unknown"),
    SystemRequest(submitted: true),
  ] {
    _ = answer(request, using: fakeSystem())
  }
}

@Test func systemSleepAndMuteDispatchDirectly() {
  var system = fakeSystem()
  var requests: [Bool] = []
  system.sleep = {
    requests.append($0)
    return true
  }
  var toggles = 0
  system.toggleMute = {
    toggles += 1
    return toggles == 1 ? nil : "The current audio output does not support mute control."
  }
  #expect(answer(SystemRequest(submitted: true, action: "sleep"), using: system) == nil)
  #expect(answer(SystemRequest(submitted: true, action: "sleep-displays"), using: system) == nil)
  #expect(answer(SystemRequest(submitted: true, action: "toggle-mute"), using: system) == nil)
  let unsupported = answer(SystemRequest(submitted: true, action: "toggle-mute"), using: system)
  #expect(
    (unsupported?["items"] as? [SystemView])?.first?["title"] as? String
      == "The current audio output does not support mute control.")
  #expect(requests == [false, true] && toggles == 2)
}

@Test func systemHiddenFilesReadsLegacyValues() {
  #expect(hiddenFilesPreference(true))
  #expect(hiddenFilesPreference("YES"))
  #expect(hiddenFilesPreference("true"))
  #expect(!hiddenFilesPreference(false))
  #expect(!hiddenFilesPreference("FALSE"))
  #expect(hiddenFilesPreference("1") && !hiddenFilesPreference("0"))
  #expect(!hiddenFilesPreference(nil))
}

@Test func systemHiddenFilesShowsBothStatesAndDispatchesThePresentedAction() throws {
  var shown = false
  var changes: [Bool] = []
  var system = fakeSystem()
  system.showsHiddenFiles = { shown }
  system.setHiddenFiles = {
    changes.append($0)
    shown = $0
    return nil
  }
  for (title, state, icon, action) in [
    ("Show Hidden Files", "Hidden now", "eye", "show-hidden-files"),
    ("Hide Hidden Files", "Showing now", "eye.slash", "hide-hidden-files"),
  ] {
    let view = answer(SystemRequest(input: "hidden", rootMatch: true), using: system)
    let rows = try #require(view?["items"] as? [SystemView])
    let row = try #require(rows.first)
    let run = try #require((row["actions"] as? [SystemView])?.first)
    #expect(rows.count == 1 && row["id"] as? String == "hidden-files")
    #expect(row["title"] as? String == title && row["icon"] as? String == icon)
    #expect(row["subtitle"] as? String == state + " · relaunches Finder")
    #expect(run["action"] as? String == action && run["hidden"] as? Bool == true)
    #expect(answer(SystemRequest(submitted: true, action: action), using: system) == nil)
  }
  #expect(changes == [true, false])
}

@Test(
  arguments: [
    (" SHOW Hidden Files ", false, "Show Hidden Files", "show-hidden-files"),
    ("show hidden", true, "Hidden files are already visible", nil),
    ("hide dotfiles", true, "Hide Hidden Files", "hide-hidden-files"),
    ("hide hidden files", false, "Hidden files are already hidden", nil),
    ("dotfiles", false, "Show Hidden Files", "show-hidden-files"),
  ] as [(String, Bool, String, String?)])
func systemHiddenFilesRespectsExplicitDirection(
  _ query: String, _ shown: Bool, _ title: String, _ action: String?
) throws {
  var system = fakeSystem()
  system.showsHiddenFiles = { shown }
  let view = answer(SystemRequest(input: query, rootMatch: true), using: system)
  let row = try #require((view?["items"] as? [SystemView])?.first)
  let actions = try #require(row["actions"] as? [SystemView])
  #expect(row["title"] as? String == title)
  #expect(actions.compactMap { $0["action"] as? String } == (action.map { [$0] } ?? []))
  #expect(actions.count == (action == nil ? 0 : 1))
}

@Test func systemEjectScansOnceAndReportsEachWholeDisk() throws {
  let backup = EjectDisk(device: "disk4", volumes: ["Archive", "Backup"])
  let installer = EjectDisk(device: "disk5", volumes: ["Wicket Installer"])
  let work = EjectDisk(device: "disk6", volumes: ["Work"])
  var system = fakeSystem()
  var scanDeadlines: [DispatchTime] = []
  system.disks = { deadline in
    scanDeadlines.append(deadline)
    return [backup, installer, work]
  }
  system.eject = { disks, deadline in
    #expect(disks == [backup, installer, work])
    #expect(scanDeadlines == [deadline])
    return [
      "disk4": "Could not eject. Check if the disk is in use.",
      "disk6": "Eject not started. Time ran out.",
    ]
  }
  let response = answer(SystemRequest(submitted: true, action: "eject"), using: system)
  let view = try #require(response)
  let rows = try #require(view["items"] as? [SystemView])
  #expect(scanDeadlines.count == 1 && view.keys.sorted() == ["items"])
  #expect(rows.compactMap { $0["title"] as? String } == ["Archive, Backup", "Wicket Installer", "Work"])
  #expect(
    rows.compactMap { $0["subtitle"] as? String } == [
      "Could not eject. Check if the disk is in use.", "Ejected", "Eject not started. Time ran out.",
    ])
  #expect(rows.allSatisfy { ($0["actions"] as? [SystemView])?.isEmpty == true })
}

@Test func systemEjectReportsAnEmptyOrUnreadableInventory() {
  var system = fakeSystem()
  let request = SystemRequest(submitted: true, action: "eject")
  system.disks = { _ in [] }
  let empty = answer(request, using: system)
  #expect((empty?["items"] as? [SystemView])?.first?["title"] as? String == "No disks to eject")
  system.disks = { _ in nil }
  let unreadable = answer(request, using: system)
  #expect(
    (unreadable?["items"] as? [SystemView])?.first?["title"] as? String == "Could not read mounted disks.")
}

@Test func systemEjectSkipsLaunchesAfterTheDeadline() {
  let disk = EjectDisk(device: "wicket-test-no-device", volumes: ["Test"])
  let errors = SystemActions.live.eject([disk], .now())
  #expect(errors == [disk.device: "Eject not started. Time ran out."])
}

@MainActor @Test func systemRootSearchUsesStaticItemsAndNarrowHiddenFilesMatch() throws {
  let command = try official("system")
  #expect(!command.manifest.hasCommandPage && command.manifest.fields.isEmpty)
  #expect(command.commandHotkeyTarget == nil)
  #expect(
    Set(command.items.map(\.id)) == [
      "mute", "eject", "sleep", "sleep-displays", "sound-settings", "wifi-settings",
      "bluetooth-settings", "accessibility-settings",
    ])
  for query in ["mute", "unmute", "audio", "sound"] {
    #expect(command.rootItems(SearchQuery(query)).contains { $0.row.id == "item:mute" })
    #expect(!command.manifest.matches(query))
  }
  for query in ["hidden", "hidden files", " SHOW Hidden Files ", "hide hidden", "dotfiles"] {
    #expect(command.manifest.matches(query))
    #expect(!command.rootItems(SearchQuery(query)).contains { $0.row.id == "item:hidden-files" })
  }
  for query in ["", "hid", "hidden folders near me", "find hidden files", "eject", "sleep"] {
    #expect(!command.manifest.matches(query))
  }
}
