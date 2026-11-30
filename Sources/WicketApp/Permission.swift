import AVFoundation
@preconcurrency import ApplicationServices
import EventKit
import Foundation

/// A macOS permission an extension declares in its manifest (`permissions`). macOS grants it to Wicket,
/// the responsible process of every program Wicket starts, so one grant serves every enabled extension and
/// whatever the agent runs: a declaration tells the user and lets Wicket ask first, and confines nothing.
enum Permission: String, Codable, Sendable, CaseIterable {
  case accessibility, calendar

  /// Where it stands for Wicket.
  enum Status: String, Codable, Sendable { case granted, askable, denied }

  /// Its pane in System Settings, Privacy & Security.
  var pane: URL {
    let name = self == .accessibility ? "Accessibility" : "Calendars"
    return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + name)!
  }
  var title: String { self == .accessibility ? "Accessibility" : "Calendar" }

  /// Ask inline when macOS allows it. An extension gate also replays the request the program did not get.
  func requestRow(_ status: Status, neededBy name: String, rerun: Address? = nil) -> Row? {
    let open = RowAction.open(pane, title: "Open Privacy & Security")
    let (subtitle, action): (String, RowAction)
    switch (self, status) {
    case (_, .granted): return nil
    case (.accessibility, _):
      // An older grant can still show its switch on after an update or rebuild.
      (subtitle, action) = ("\(name) needs it. If on, remove (–) and re-add Wicket.", open)
    case (.calendar, .askable):
      (subtitle, action) = (
        "\(name) needs it", RowAction(.grant(.calendar, then: rerun), title: "Allow Calendar Access")
      )
    case (.calendar, .denied):
      (subtitle, action) = ("\(name) needs it. Turn on Wicket under Calendars", open)
    }
    var row = Row(
      id: "permission:" + rawValue, title: "Allow \(title) for Wicket",
      subtitle: subtitle, icon: self == .accessibility ? "lock" : "calendar", actions: [action])
    row.permission = self
    return row
  }
}

/// The system's permission state, behind closures so tests never touch TCC. Reading a status never
/// prompts. Calendar can be asked for inline, and Accessibility is granted in System Settings.
struct Permissions: Sendable {
  var status: @Sendable (Permission) -> Permission.Status
  /// Asks macOS from Wicket's own process, so the prompt names Wicket; returns once the user answered.
  var request: @MainActor @Sendable (Permission) async -> Void
  /// Ask macOS to list Wicket in Accessibility before opening the pane.
  var prepareAccessibility: @MainActor @Sendable () -> Void = {}

  static let system = Permissions(
    status: { permission in
      switch permission {
      case .accessibility: return AXIsProcessTrusted() ? .granted : .denied
      case .calendar:
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .askable
        default: return .denied
        }
      }
    },
    request: { permission in
      guard permission == .calendar else { return }
      _ = try? await EKEventStore().requestFullAccessToEvents()
    },
    prepareAccessibility: {
      let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    })

  var microphone: @Sendable () -> Permission.Status = {
    switch AVAudioApplication.shared.recordPermission {
    case .granted: .granted
    case .undetermined: .askable
    default: .denied
    }
  }

  func snapshot() -> [String: Permission.Status] {
    var values = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0.rawValue, status($0)) })
    values["microphone"] = microphone()
    return values
  }
}
