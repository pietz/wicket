import Foundation
import SwiftUI

struct ConfirmationContent: Equatable, Sendable {
  let title: String
  let body: String
  var details: String?
  var allow = "Allow once"
  var decline = "Don't allow"
  var allowIcon: String?
  var declineIcon: String?
  var consequence: String?
  var destructive = false

  static func target(_ allowed: Bool) -> String { allowed ? "#confirm" : "#cancel" }

  static func agent(_ permission: AgentPermission, name: String, folder: URL) -> Self {
    let verbs: [AgentPermission.Kind: String] = [
      .edit: "edit files", .read: "read files", .execute: "run a command", .delete: "delete files",
    ]
    // Resolve existing links even when the requested file does not exist yet.
    func resolved(_ url: URL) -> URL {
      url.pathComponents.dropFirst().reduce(URL(fileURLWithPath: "/")) {
        $0.appending(path: $1).resolvingSymlinksInPath()
      }.standardizedFileURL
    }
    let working = resolved(folder)
    let outside = permission.paths.contains { path in
      let url = resolved(path.hasPrefix("/") ? URL(fileURLWithPath: path) : working.appending(path: path))
      return !url.pathComponents.starts(with: working.pathComponents)
    }
    let deleting = permission.kind == .delete
    let consequence =
      outside
      ? (deleting ? "Deletes files outside the working folder." : "Reaches outside the working folder.")
      : (deleting ? "Deletes the listed files." : nil)
    let paths = permission.paths.map { path in
      path.hasPrefix(folder.path + "/")
        ? String(path.dropFirst(folder.path.count + 1))
        : (path as NSString).abbreviatingWithTildeInPath
    }.joined(separator: ", ")
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return Self(
      title: "Allow \(name) to \(verbs[permission.kind] ?? "continue")?",
      body: permission.command ?? (paths.isEmpty ? permission.title : paths),
      details: (try? encoder.encode(permission.raw)).map { String(decoding: $0, as: UTF8.self) },
      allow: deleting ? "Allow deletion" : "Allow once", consequence: consequence, destructive: deleting)
  }
}

/// The native inline review for an action or an agent permission request.
struct ConfirmationView: View {
  let content: ConfirmationContent
  @Environment(\.page) private var context

  var body: some View {
    VStack(alignment: .leading, spacing: context.size(6)) {
      Text(content.title).font(.system(size: context.size(17), weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Text(content.body).foregroundStyle(.secondary)
      if let consequence = content.consequence { Text(consequence) }
    }.lineLimit(2).fixedSize(horizontal: false, vertical: true)
  }
}
