import Foundation
import Testing

@testable import WicketApp

@MainActor @Test func unrelatedFolderWritesDoNotReloadConfiguration() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = ConfigurationStore(url: root.appending(path: "config.json"))
  var count = 0
  store.onChange = { _ in count += 1 }
  store.start()
  #expect(await eventually { count > 0 })
  try await Task.sleep(for: .milliseconds(300))
  let baseline = count
  try Data("{}".utf8).write(to: root.appending(path: "usage.json"))
  try await Task.sleep(for: .milliseconds(400))
  #expect(count == baseline)
}

/// A Settings slider steps faster than the watcher reports its own write; reloading that write again would
/// redraw the page from it, and a step taken meanwhile would jump back.
@MainActor @Test func theStoresOwnWriteIsLoadedOnceNotAgainByTheWatcher() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appending(path: "config.json")
  let store = ConfigurationStore(url: url)
  var count = 0
  store.onChange = { _ in count += 1 }
  store.start()
  #expect(await eventually { count > 0 })
  try await Task.sleep(for: .milliseconds(300))
  let baseline = count
  #expect(store.change { try $0.set("transparency", to: 0.5) })
  #expect(count == baseline + 1)
  try await Task.sleep(for: .milliseconds(400))
  #expect(count == baseline + 1)

  // Another program's edit still loads.
  let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "0.5", with: "0.7")
  try Data(text.utf8).write(to: url)
  #expect(await eventually { store.configuration.transparency == 0.7 })
}
