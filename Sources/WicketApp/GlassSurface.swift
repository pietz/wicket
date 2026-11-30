import AppKit
import ObjCBoundary
import SwiftUI

struct GlassSurface: View {
  let radius: CGFloat
  let tint: Double
  let blur: Double
  var drawsGlass = true

  var body: some View {
    if drawsGlass {
      // Regular glass supplies its own Reduce Transparency treatment and Increase Contrast rim.
      GlassSlab(radius: radius, tint: tint, blur: blur)
        // Recreate the slab when the patch is turned off so AppKit supplies its own blur again.
        .id(blur == 1)
    } else {
      // The backdrop isn't available offscreen. Blend the tint over a regular-like backing.
      RoundedRectangle(cornerRadius: radius, style: .continuous)
        .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85 + 0.15 * tint))
    }
  }
}

/// One state per slab. AppKit rebuilds the private filter on layout and appearance changes, and
/// Core Animation copies it when assigned to the layer.
struct GlassBlur {
  static let filterType = "glassBackground"
  static let radiusKey = "inputBlurRadius"
  private var lastWrite: (baseline: Double, radius: Double)?
  /// The filter holding the last write. A rebuilt filter is a new object even when its stock radius
  /// equals that write, so identity, not the value, tells a fresh AppKit baseline from our own write.
  private var installed: (filter: NSObject, index: Int)?

  private static func radius(in filter: NSObject) -> Double? {
    guard let number = WKValueForKey(filter, radiusKey) as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite, number.doubleValue >= 0
    else { return nil }
    return number.doubleValue
  }

  /// Returns nil when there is no usable glass background. A failed read or write leaves the layer alone.
  mutating func patch(_ filters: inout [Any], multiplier: Double) -> Bool? {
    guard multiplier != 1, multiplier.isFinite else { return nil }
    for (index, item) in filters.enumerated() {
      guard let filter = item as? NSObject,
        filter.responds(to: NSSelectorFromString("type")),
        filter.responds(to: NSSelectorFromString("inputKeys")),
        WKValueForKey(filter, "type") as? String == Self.filterType,
        let keys = WKValueForKey(filter, "inputKeys") as? [String], keys.contains(Self.radiusKey),
        let stored = Self.radius(in: filter)
      else { continue }
      let previous = lastWrite.flatMap { installed?.filter === filter && $0.radius == stored ? $0 : nil }
      let baseline = previous?.baseline ?? stored
      let target = baseline * multiplier
      guard target.isFinite else { continue }
      if abs(stored - target) < 0.001 {
        lastWrite = previous
        return false
      }
      guard let copy = WKCopy(filter) as? NSObject, copy !== filter, Self.radius(in: copy) != nil,
        WKSetValueForKey(copy, NSNumber(value: target), Self.radiusKey),
        let written = Self.radius(in: copy), abs(written - target) < 0.001
      else { continue }
      filters[index] = copy
      installed = (copy, index)
      lastWrite = (baseline, written)
      return true
    }
    return nil
  }

  @MainActor @discardableResult mutating func apply(_ multiplier: Double, in layer: CALayer) -> Bool {
    if var filters = layer.filters, let changed = patch(&filters, multiplier: multiplier) {
      if changed, let index = installed?.index {
        layer.filters = filters
        // Core Animation stores its own copy of each assigned filter.
        if let stored = layer.filters, stored.indices.contains(index), let filter = stored[index] as? NSObject
        {
          installed?.filter = filter
        }
      }
      return true
    }
    return layer.sublayers?.contains { apply(multiplier, in: $0) } ?? false
  }
}

private struct GlassSlab: NSViewRepresentable {
  let radius: CGFloat
  let tint: Double
  let blur: Double
  func makeNSView(context: Context) -> GlassSlabView { GlassSlabView() }
  func updateNSView(_ view: GlassSlabView, context: Context) {
    view.update(radius: radius, tint: tint, blur: blur)
  }
}

final class GlassSlabView: NSView {
  private let glass = NSGlassEffectView()
  private var tint = 0.0
  private var blur = 1.0
  private var patch = GlassBlur()
  private var scheduled = false

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    glass.style = .regular
    glass.contentView = NSView()
    addSubview(glass)
    for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(changed), name: name, object: nil)
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(displayOptionsChanged),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(radius: CGFloat, tint: Double, blur: Double) {
    guard glass.cornerRadius != radius || self.tint != tint || self.blur != blur else { return }
    if glass.cornerRadius != radius { glass.cornerRadius = radius }
    if self.tint != tint {
      self.tint = tint
      updateTint()
    }
    self.blur = blur
    scheduleApply()
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() {
    super.layout()
    glass.frame = bounds
    scheduleApply()
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateTint()
    scheduleApply()
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    scheduleApply()
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    let names: [Notification.Name] = [
      NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
      NSWindow.didChangeScreenNotification,
    ]
    for name in names {
      NotificationCenter.default.removeObserver(self, name: name, object: window)
      if let newWindow {
        NotificationCenter.default.addObserver(
          self, selector: #selector(changed), name: name, object: newWindow)
      }
    }
  }
  @objc private func changed(_ notification: Notification) { scheduleApply() }

  @objc private func displayOptionsChanged(_ notification: Notification) {
    updateTint()
    scheduleApply()
  }

  private func updateTint() {
    // The effect can keep the resolved colour, so resolve it again when the view's appearance changes.
    var color: NSColor?
    if tint > 0 {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        color = NSColor.windowBackgroundColor.usingColorSpace(.extendedSRGB)?.withAlphaComponent(tint)
      }
    }
    if glass.tintColor != color { glass.tintColor = color }
  }

  /// AppKit can rebuild the filter after layout, tint and state changes. Patch on the next turn.
  private func scheduleApply() {
    guard blur != 1, !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.scheduled = false
      self?.apply()
    }
  }
  private func apply() {
    guard blur != 1, let layer = glass.layer else { return }
    patch.apply(blur, in: layer)
  }
}
