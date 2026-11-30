import AppKit
import ObjCBoundary
import SwiftUI

struct GlassSurface: View {
  let radius: CGFloat
  let opacity: Double
  let blur: Double
  var drawsGlass = true
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    Group {
      if drawsGlass && opacity < 1 {
        // Regular glass supplies its own Reduce Transparency treatment and Increase Contrast rim. Opacity
        // is a plain layer over untinted glass: the glass lifts its own tint colour toward white, so 90%
        // tint read whiter than the 100% fill instead of blending into it.
        GlassSlab(radius: radius, blur: blur)
          .overlay { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(opacity)) }
      } else {
        // Cover the backdrop completely at 100%, and approximate the glass when drawing offscreen.
        shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.85 + 0.15 * opacity))
      }
    }
    .overlay {
      if contrast == .increased {
        shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
          .opacity(Self.contrastRim(opacity: opacity, drawsGlass: drawsGlass))
      }
    }
  }

  /// With Increase Contrast, the Opacity layer covers the glass's own rim, so a separator fades in as
  /// much as the rim is covered; at 0% only the glass's rim shows, avoiding a double line.
  static func contrastRim(opacity: Double, drawsGlass: Bool) -> Double {
    drawsGlass ? min(1, max(0, opacity)) : 1
  }
}

/// One state per slab. AppKit rebuilds the private filter on layout and appearance changes, and
/// Core Animation copies it when assigned to the layer.
struct GlassBlur {
  static let filterType = "glassBackground"
  static let radiusKey = "inputBlurRadius"
  static let opacityKeys = ["inputBlurOpacity0", "inputBlurOpacity1"]
  // At the stock radius of 5, AppKit mixes in 40% blur at 56pt, 53% at 95pt, and 80% at full card height.
  // The active band distances are zero, the blur fill matches, and bleed opacity is zero. Matching the
  // card's mix and scaling the same radius gives both centres the same blend of sharp and blurred backdrop.
  private static let cardBlurMix = 0.8
  private var lastWrite: (baseline: Double, radius: Double)?
  /// The filter holding the last write. A rebuilt filter is a new object even when its stock radius
  /// equals that write, so identity, not the value, tells a fresh AppKit baseline from our own write.
  private var installed: (filter: NSObject, index: Int)?

  private static func value(_ key: String, in filter: NSObject) -> Double? {
    guard let number = WKValueForKey(filter, key) as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID(),
      number.doubleValue.isFinite, number.doubleValue >= 0
    else { return nil }
    return number.doubleValue
  }

  /// Returns nil when there is no usable glass background. A failed read or write leaves the layer alone.
  mutating func patch(_ filters: inout [Any], multiplier: Double) -> Bool? {
    guard multiplier.isFinite, multiplier >= 0 else { return nil }
    for (index, item) in filters.enumerated() {
      guard let filter = item as? NSObject,
        filter.responds(to: NSSelectorFromString("type")),
        filter.responds(to: NSSelectorFromString("inputKeys")),
        WKValueForKey(filter, "type") as? String == Self.filterType,
        let keys = WKValueForKey(filter, "inputKeys") as? [String], keys.contains(Self.radiusKey),
        Self.opacityKeys.allSatisfy(keys.contains), let stored = Self.value(Self.radiusKey, in: filter)
      else { continue }
      let previous = lastWrite.flatMap { installed?.filter === filter && $0.radius == stored ? $0 : nil }
      let baseline = previous?.baseline ?? stored
      let radius = baseline * multiplier
      let bands = Self.opacityKeys.compactMap { key in
        Self.value(key, in: filter).map { (key: key, stored: $0, target: Self.cardBlurMix) }
      }
      guard radius.isFinite, bands.count == Self.opacityKeys.count,
        bands.allSatisfy({ $0.stored <= 1 })
      else { continue }
      let edits = (bands + [(Self.radiusKey, stored, radius)]).filter { abs($0.stored - $0.target) >= 0.001 }
      if edits.isEmpty {
        lastWrite = previous
        return false
      }
      guard let copy = WKCopy(filter) as? NSObject, copy !== filter,
        edits.allSatisfy({ edit in
          Self.value(edit.key, in: copy) != nil
            && WKSetValueForKey(copy, NSNumber(value: edit.target), edit.key)
            && Self.value(edit.key, in: copy).map { abs($0 - edit.target) < 0.001 } == true
        }),
        let written = Self.value(Self.radiusKey, in: copy), abs(written - radius) < 0.001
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
  let blur: Double
  func makeNSView(context: Context) -> GlassSlabView { GlassSlabView() }
  func updateNSView(_ view: GlassSlabView, context: Context) {
    view.update(radius: radius, blur: blur)
  }
}

final class GlassSlabView: NSView {
  private let glass = NSGlassEffectView()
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
      self, selector: #selector(changed),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(radius: CGFloat, blur: Double) {
    guard glass.cornerRadius != radius || self.blur != blur else { return }
    if glass.cornerRadius != radius { glass.cornerRadius = radius }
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

  /// AppKit can rebuild the filter after layout and state changes. Patch on the next turn.
  private func scheduleApply(retryIfMissing: Bool = true) {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      scheduled = false
      // The first layout can finish a turn before AppKit attaches the glass's backdrop layer.
      if !apply(), retryIfMissing, window != nil { scheduleApply(retryIfMissing: false) }
    }
  }

  private func apply() -> Bool {
    guard let layer = glass.layer else { return false }
    return patch.apply(blur, in: layer)
  }
}
