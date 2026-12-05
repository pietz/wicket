import AppKit
import CoreAudio
import Darwin
import DiskArbitration
import Foundation
import IOKit.pwr_mgt
import Synchronization

extension SystemActions {
  static var live: Self {
    Self(
      sleep: sleepMac, isMuted: { outputMute()?.muted }, setMuted: setOutputMute,
      disks: mountedDisks, eject: ejectDisks,
      showsHiddenFiles: finderShowsHiddenFiles, setHiddenFiles: setFinderHiddenFiles)
  }
}

private func command(_ path: String, _ arguments: [String], output: Pipe? = nil) -> Process {
  let process = Process()
  process.executableURL = URL(filePath: path)
  process.arguments = arguments
  process.standardInput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  process.standardOutput = (output as Any?) ?? FileHandle.nullDevice
  return process
}

private func run(_ path: String, _ arguments: [String]) -> Bool {
  let process = command(path, arguments)
  guard (try? process.run()) != nil else { return false }
  process.waitUntilExit()
  return process.terminationStatus == 0
}

private func sleepMac(displaysOnly: Bool) -> Bool {
  if displaysOnly { return run("/usr/bin/pmset", ["displaysleepnow"]) }
  let port = IOPMFindPowerManagement(0)
  guard port != 0 else { return false }
  defer { IOServiceClose(port) }
  return IOPMSleepSystem(port) == kIOReturnSuccess
}

private let finderDomain = "com.apple.finder"
private let hiddenFilesKey = "AppleShowAllFiles"

func hiddenFilesPreference(_ value: Any?) -> Bool {
  // Read string values as `defaults` and UserDefaults do: "YES", "true" and "1" all mean on.
  if let text = value as? String { return (text as NSString).boolValue }
  return value as? Bool ?? false
}

private func finderShowsHiddenFiles() -> Bool {
  hiddenFilesPreference(CFPreferencesCopyAppValue(hiddenFilesKey as CFString, finderDomain as CFString))
}

private func setFinderHiddenFiles(_ show: Bool) -> String? {
  // A repeated request must not relaunch Finder, which can interrupt a copy.
  guard finderShowsHiddenFiles() != show else { return nil }
  CFPreferencesSetAppValue(
    hiddenFilesKey as CFString, show ? kCFBooleanTrue : kCFBooleanFalse,
    finderDomain as CFString)
  guard CFPreferencesAppSynchronize(finderDomain as CFString) else {
    return "Could not save Finder’s hidden files setting."
  }

  // Finder's normal quit request can require Automation. Ask only the current Finder process
  // to terminate, then wait for it to leave before asking Launch Services to open it again.
  if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderDomain).first {
    let pid = finder.processIdentifier
    if !finder.isTerminated, kill(pid, SIGTERM) != 0, errno != ESRCH {
      return "The setting was saved. Relaunch Finder to apply it."
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while !finder.isTerminated, kill(pid, 0) == 0, ContinuousClock.now < deadline {
      RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    if !finder.isTerminated, kill(pid, 0) == 0 {
      return "The setting was saved. Relaunch Finder to apply it."
    }
  }
  guard run("/usr/bin/open", ["-g", "-j", "-b", finderDomain]) else {
    return "The setting was saved. Open Finder to apply it."
  }
  return nil
}

// MARK: - Core Audio

private let audioSystem = AudioObjectID(kAudioObjectSystemObject)

private func audioProperty(
  _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput
) -> AudioObjectPropertyAddress {
  AudioObjectPropertyAddress(
    mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

private func readAudio<T>(_ device: AudioObjectID, _ property: AudioObjectPropertyAddress, as initial: T)
  -> T?
{
  var property = property
  var value = initial
  var size = UInt32(MemoryLayout<T>.size)
  let status = withUnsafeMutableBytes(of: &value) { bytes in
    AudioObjectGetPropertyData(device, &property, 0, nil, &size, bytes.baseAddress!)
  }
  return status == noErr ? value : nil
}

private func settable(_ device: AudioObjectID, _ property: AudioObjectPropertyAddress) -> Bool {
  var property = property
  var writable = DarwinBoolean(false)
  return AudioObjectIsPropertySettable(device, &property, &writable) == noErr && writable.boolValue
}

private func defaultOutput() -> AudioObjectID? {
  readAudio(
    audioSystem,
    audioProperty(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal),
    as: AudioObjectID(kAudioObjectUnknown))
}

private let muteProperty = audioProperty(kAudioDevicePropertyMute)

private func outputMute() -> (device: AudioObjectID, muted: Bool)? {
  guard let device = defaultOutput(), device != kAudioObjectUnknown,
    settable(device, muteProperty), let muted = readAudio(device, muteProperty, as: UInt32(0))
  else { return nil }
  return (device, muted != 0)
}

private func setOutputMute(_ mute: Bool) -> MuteChange {
  guard let output = outputMute() else { return .failed(unsupportedMute) }
  guard defaultOutput() == output.device else { return .failed("The audio output changed. Try again.") }
  guard output.muted != mute else { return .unchanged }
  var property = muteProperty
  var value: UInt32 = mute ? 1 : 0
  guard
    AudioObjectSetPropertyData(
      output.device, &property, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
  else { return .failed("Could not change mute on the current audio output.") }
  return .changed
}

// MARK: - Disks

private struct DiskInventory: Decodable {
  struct Entry: Decodable {
    let device: String
    let partitions: [Entry]?
    let stores: [Entry]?
    let volumes: [Entry]?

    enum CodingKeys: String, CodingKey {
      case device = "DeviceIdentifier"
      case partitions = "Partitions"
      case stores = "APFSPhysicalStores"
      case volumes = "APFSVolumes"
    }

    var leaves: [Entry] { partitions.flatMap { $0.isEmpty ? nil : $0 } ?? [self] }
  }
  let disks: [Entry]

  enum CodingKeys: String, CodingKey { case disks = "AllDisksAndPartitions" }
}

private func mountedDisks(deadline: DispatchTime) -> [EjectDisk]? {
  // Disk Arbitration and the inventory read can block. Wicket cleans up the process tree on exit.
  let result = Mutex<[EjectDisk]?>(nil)
  let finished = DispatchSemaphore(value: 0)
  DispatchQueue.global().async {
    let disks = scanMountedDisks()
    result.withLock { $0 = disks }
    finished.signal()
  }
  guard finished.wait(timeout: deadline) == .success else { return nil }
  return result.withLock { $0 }
}

private func scanMountedDisks() -> [EjectDisk]? {
  guard let session = DASessionCreate(nil) else { return nil }
  let pipe = Pipe()
  let process = command("/usr/sbin/diskutil", ["list", "-plist"], output: pipe)
  guard (try? process.run()) != nil else { return nil }
  let data = pipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0,
    let inventory = try? PropertyListDecoder().decode(DiskInventory.self, from: data)
  else { return nil }

  func disk(_ entry: DiskInventory.Entry) -> DADisk? {
    DADiskCreateFromBSDName(nil, session, "/dev/" + entry.device)
  }
  let startupDisk = DADiskCreateFromVolumePath(nil, session, URL(filePath: "/") as CFURL)
    .flatMap { DADiskCopyWholeDisk($0) }.flatMap { DADiskGetBSDName($0).map { String(cString: $0) } }
  let containers = inventory.disks.filter { $0.stores != nil }
  return inventory.disks.compactMap { whole in
    guard whole.device != startupDisk, whole.stores == nil, let wholeDisk = disk(whole),
      let description = DADiskCopyDescription(wholeDisk) as? [String: Any]
    else { return nil }
    let image = description[kDADiskDescriptionDeviceProtocolKey as String] as? String == "Disk Image"
    guard image || description[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false
    else { return nil }

    let leaves = whole.leaves
    let ids = Set(leaves.map(\.device))
    let related = containers.filter { $0.stores?.contains { ids.contains($0.device) } == true }
    // A container spanning multiple whole disks cannot safely be offered as a single disk action.
    guard
      related.allSatisfy({
        $0.device != startupDisk && $0.stores?.allSatisfy { ids.contains($0.device) } == true
      })
    else { return nil }
    let volumes = (leaves + related.flatMap { $0.volumes ?? [] }).compactMap { entry -> String? in
      guard let partition = disk(entry),
        let description = DADiskCopyDescription(partition) as? [String: Any],
        description[kDADiskDescriptionVolumePathKey as String] != nil
      else { return nil }
      return description[kDADiskDescriptionVolumeNameKey as String] as? String ?? entry.device
    }
    guard !volumes.isEmpty else { return nil }
    return EjectDisk(device: whole.device, volumes: volumes.sorted(), image: image)
  }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

private func ejectDisks(_ disks: [EjectDisk], deadline: DispatchTime) -> [String: String] {
  let errors = ejectTogether(disks, deadline: deadline)
  // An image stored on an external drive keeps that drive busy until it detaches, so retry busy
  // drives once after any image ejected rather than delaying every drive behind the images.
  guard disks.contains(where: { $0.image && errors[$0.device] == nil }) else { return errors }
  let busy = disks.filter { !$0.image && errors[$0.device] == busyDisk }
  let retried = Set(busy.map(\.device))
  return errors.filter { !retried.contains($0.key) }.merging(ejectTogether(busy, deadline: deadline)) { $1 }
}

private let busyDisk = "Could not eject. Check if the disk is in use."

private func ejectTogether(_ disks: [EjectDisk], deadline: DispatchTime) -> [String: String] {
  // Start eligible ejects before waiting for any, within the budget the disk scan started.
  var errors: [String: String] = [:]
  let running = disks.compactMap { disk -> (EjectDisk, Process)? in
    guard DispatchTime.now() < deadline else {
      errors[disk.device] = "Eject not started. Time ran out."
      return nil
    }
    let process = command("/usr/sbin/diskutil", ["eject", "/dev/" + disk.device])
    guard (try? process.run()) != nil else {
      errors[disk.device] = "Could not start eject"
      return nil
    }
    return (disk, process)
  }
  while running.contains(where: { $0.1.isRunning }), DispatchTime.now() < deadline {
    Thread.sleep(forTimeInterval: 0.05)
  }
  for (disk, process) in running {
    if process.isRunning {
      process.terminate()
      errors[disk.device] = "Eject timed out. Check Finder."
    } else if process.terminationStatus != 0 {
      errors[disk.device] = busyDisk
    }
  }
  return errors
}
