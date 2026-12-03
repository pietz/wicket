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
    disks: {
      Issue.record("Unexpected disk scan")
      return []
    },
    eject: { _ in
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
func systemEffectsRequireSubmissionAndTheExactAction(_ action: String) throws {
  for request in [
    SystemRequest(action: action),
    SystemRequest(submitted: true, action: action, rootMatch: true),
    SystemRequest(submitted: true, action: action + "-unknown"),
    SystemRequest(submitted: true),
  ] {
    _ = try answer(request, using: fakeSystem(), staticRows: { [] })
  }
}

@Test func systemSleepAndMuteDispatchDirectly() throws {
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
  #expect(try answer(SystemRequest(submitted: true, action: "sleep"), using: system) == nil)
  #expect(try answer(SystemRequest(submitted: true, action: "sleep-displays"), using: system) == nil)
  #expect(try answer(SystemRequest(submitted: true, action: "toggle-mute"), using: system) == nil)
  let unsupported = try answer(SystemRequest(submitted: true, action: "toggle-mute"), using: system)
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
    let view = try answer(SystemRequest(input: "hidden", rootMatch: true), using: system)
    let rows = try #require(view?["items"] as? [SystemView])
    let row = try #require(rows.first)
    let run = try #require((row["actions"] as? [SystemView])?.first)
    #expect(rows.count == 1 && row["id"] as? String == "hidden-files")
    #expect(row["title"] as? String == title && row["icon"] as? String == icon)
    #expect(row["subtitle"] as? String == state + " · relaunches Finder")
    #expect(run["action"] as? String == action && run["hidden"] as? Bool == true)
    #expect(try answer(SystemRequest(submitted: true, action: action), using: system) == nil)
  }
  #expect(changes == [true, false])
}

@Test func systemEjectScansOnceAndReportsEachWholeDisk() throws {
  let backup = EjectDisk(device: "disk4", volumes: ["Archive", "Backup"])
  let installer = EjectDisk(device: "disk5", volumes: ["Wicket Installer"])
  var system = fakeSystem()
  var scans = 0
  system.disks = {
    scans += 1
    return [backup, installer]
  }
  system.eject = { disks in
    #expect(disks == [backup, installer])
    return ["disk4": "Could not eject. Check if the disk is in use."]
  }
  let response = try answer(SystemRequest(submitted: true, action: "eject"), using: system)
  let view = try #require(response)
  let rows = try #require(view["items"] as? [SystemView])
  #expect(scans == 1 && view.keys.sorted() == ["items"])
  #expect(rows.compactMap { $0["title"] as? String } == ["Archive, Backup", "Wicket Installer"])
  #expect(
    rows.compactMap { $0["subtitle"] as? String } == [
      "Could not eject. Check if the disk is in use.", "Ejected",
    ])
  #expect(rows.allSatisfy { ($0["actions"] as? [SystemView])?.isEmpty == true })
}

@Test func systemEjectReportsAnEmptyOrUnreadableInventory() throws {
  var system = fakeSystem()
  let request = SystemRequest(submitted: true, action: "eject")
  system.disks = { [] }
  let empty = try answer(request, using: system)
  #expect((empty?["items"] as? [SystemView])?.first?["title"] as? String == "No disks to eject")
  system.disks = { nil }
  let unreadable = try answer(request, using: system)
  #expect(
    (unreadable?["items"] as? [SystemView])?.first?["title"] as? String == "Could not read mounted disks.")
}

@MainActor @Test func systemHeadlessListsQuickActionsAndFiltersThem() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let (listStatus, list) = try await cli(root, ["--extension", "system"])
  #expect(listStatus == 0)
  #expect(
    Set(list["items"].array.compactMap { $0["id"].string }) == [
      "mute", "eject", "sleep", "sleep-displays", "hidden-files", "sound-settings", "wifi-settings",
      "bluetooth-settings", "accessibility-settings",
    ])
  #expect(list["body"] == .null && list["fields"] == .null)
  let (filteredStatus, filtered) = try await cli(root, ["--extension", "system", "--input", "sleep"])
  #expect(filteredStatus == 0)
  #expect(Set(filtered["items"].array.compactMap { $0["id"].string }) == ["sleep", "sleep-displays"])
}

@MainActor @Test func systemRootSearchUsesStaticMuteAndNarrowHiddenFilesMatch() throws {
  let command = try official("system")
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
