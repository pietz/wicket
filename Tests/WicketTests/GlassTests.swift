import AppKit
import CoreImage
import Foundation
import ObjCBoundary
import Testing

@testable import WicketApp

@Test func glassSettingsDefaultsAndDecoding() throws {
  let defaults = try JSONDecoder().decode(Configuration.self, from: Data("{}".utf8))
  #expect(defaults.appearance == .system && defaults.opacity == 0 && defaults.blur == 1)
  let set = try JSONDecoder().decode(
    Configuration.self, from: Data(#"{"appearance":"dark","opacity":1,"blur":0}"#.utf8))
  #expect(set.appearance == .dark && set.opacity == 1 && set.blur == 0)
  #expect(Configuration.Appearance.light.nsAppearance?.name == .aqua)
  #expect(Configuration.Appearance.system.nsAppearance == nil)
}

@MainActor @Test func glassOpacityResolvesTheWindowColorInEachAppearance() throws {
  let view = GlassSlabView()
  let glass = try #require(view.subviews.first as? NSGlassEffectView)
  #expect(glass.style == .regular && glass.tintColor == nil)
  view.update(radius: 28, opacity: 0.8, blur: 1)
  var colors: [NSColor] = []
  for name: NSAppearance.Name in [
    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
  ] {
    let appearance = try #require(NSAppearance(named: name))
    view.appearance = appearance
    let color = try #require(glass.tintColor)
    appearance.performAsCurrentDrawingAppearance {
      #expect(color.withAlphaComponent(1) == NSColor.windowBackgroundColor.usingColorSpace(.extendedSRGB))
    }
    #expect(abs(color.alphaComponent - 0.8) < 0.000_001)
    colors.append(color)
  }
  #expect(colors[0] != colors[1])
  view.update(radius: 28, opacity: 0, blur: 1)
  #expect(glass.tintColor == nil)
}

private final class FakeFilter: NSObject, NSCopying {
  @objc let type: String
  @objc let inputKeys: [String]
  @objc var inputBlurRadius: AnyObject? = NSNumber(value: 8)
  @objc var inputBlurOpacity0 = 0.8
  @objc var inputBlurOpacity1 = 0.8
  var ignoresWrite = false
  var copied: (() -> Any)?
  init(type: String = GlassBlur.filterType, keys: [String] = [GlassBlur.radiusKey] + GlassBlur.opacityKeys) {
    self.type = type
    inputKeys = keys
  }
  override func setValue(_ value: Any?, forKey key: String) {
    if !ignoresWrite { super.setValue(value, forKey: key) }
  }
  func copy(with zone: NSZone? = nil) -> Any {
    if let copied { return copied() }
    let copy = FakeFilter(type: type, keys: inputKeys)
    copy.inputBlurRadius = inputBlurRadius
    copy.inputBlurOpacity0 = inputBlurOpacity0
    copy.inputBlurOpacity1 = inputBlurOpacity1
    copy.ignoresWrite = ignoresWrite
    return copy
  }
}

/// Advertises the radius among its input keys but has no such key: asking for it raises.
private final class KeylessFilter: NSObject, NSCopying {
  @objc let type = GlassBlur.filterType
  @objc let inputKeys = [GlassBlur.radiusKey]
  func copy(with zone: NSZone? = nil) -> Any { KeylessFilter() }
}

@Test func patchScalesTheStockRadiusAndPicksUpAppKitRebuilds() throws {
  let glass = FakeFilter()
  let other = FakeFilter(type: "vibrantColorMatrix")
  var filters: [Any] = [other, glass]
  var blur = GlassBlur()
  #expect(blur.patch(&filters, multiplier: 1) == false)
  #expect(blur.patch(&filters, multiplier: .nan) == nil)
  #expect(blur.patch(&filters, multiplier: 2) == true)
  let copy = try #require(filters[1] as? FakeFilter)
  #expect(ObjectIdentifier(copy) != ObjectIdentifier(glass))
  #expect(ObjectIdentifier(filters[0] as AnyObject) == ObjectIdentifier(other))
  #expect(glass.inputBlurRadius as? Double == 8)
  #expect(copy.inputBlurRadius as? Double == 16)

  #expect(blur.patch(&filters, multiplier: 2) == false)
  #expect(blur.patch(&filters, multiplier: 0) == true)
  #expect((filters[1] as? FakeFilter)?.inputBlurRadius as? Double == 0)
  #expect(blur.patch(&filters, multiplier: 0.5) == true)
  #expect((filters[1] as? FakeFilter)?.inputBlurRadius as? Double == 4)

  // AppKit can rebuild the filter with a different stock value after a layout or appearance change.
  let rebuilt = try #require(filters[1] as? FakeFilter)
  rebuilt.inputBlurRadius = NSNumber(value: Float(6))
  #expect(blur.patch(&filters, multiplier: 0.5) == true)
  #expect((filters[1] as? FakeFilter)?.inputBlurRadius as? Double == 3)

  // A rebuilt filter whose stock radius equals the last write is still a fresh baseline.
  let fresh = FakeFilter()
  fresh.inputBlurRadius = NSNumber(value: Float(3))
  filters[1] = fresh
  #expect(blur.patch(&filters, multiplier: 0.5) == true)
  #expect((filters[1] as? FakeFilter)?.inputBlurRadius as? Double == 1.5)
}

@Test func patchLeavesUnknownFiltersAlone() {
  let missingRadius = FakeFilter(keys: GlassBlur.opacityKeys)
  let missingBand = FakeFilter(keys: [GlassBlur.radiusKey, "inputBlurOpacity0"])
  let image = CIFilter(name: "CIGaussianBlur") as Any
  for var filters in [[missingRadius], [missingBand], [image], ["glassBackground"], [] as [Any]] {
    var blur = GlassBlur()
    #expect(blur.patch(&filters, multiplier: 2) == nil)
  }
}

@Test func patchSkipsFiltersWhoseRadiusCannotBeReadOrWritten() {
  let text = FakeFilter()
  text.inputBlurRadius = "soft" as NSString
  let invalid = [Double.infinity, -1].map { value in
    let filter = FakeFilter()
    filter.inputBlurRadius = NSNumber(value: value)
    return filter
  }
  let keylessCopy = FakeFilter()
  keylessCopy.copied = { KeylessFilter() }
  let textCopy = FakeFilter()
  textCopy.copied = {
    let copy = FakeFilter()
    copy.inputBlurRadius = "soft" as NSString
    return copy
  }
  let refusesWrite = FakeFilter()
  refusesWrite.ignoresWrite = true
  let badFilters: [NSObject] = [KeylessFilter(), text, keylessCopy, textCopy, refusesWrite] + invalid
  for filter in badFilters {
    var blur = GlassBlur()
    var filters: [Any] = [filter]
    #expect(blur.patch(&filters, multiplier: 2) == nil)
    filters.append(FakeFilter())
    #expect(blur.patch(&filters, multiplier: 2) == true)
    #expect(ObjectIdentifier(filters[0] as AnyObject) == ObjectIdentifier(filter))
    #expect((filters[1] as? FakeFilter)?.inputBlurRadius as? Double == 16)
  }
  #expect(text.inputBlurRadius as? String == "soft")
}

/// The real private filter, when this macOS has it. A new one has no radius until AppKit gives it one.
@MainActor @Test func patchReachesNestedLayersAndIgnoresPlainOnes() {
  let root = CALayer()
  var blur = GlassBlur()
  let plain = blur.apply(0.5, in: root)
  #expect(!plain)
  #expect(root.filters == nil)
  let factory = NSSelectorFromString("filterWithType:")
  guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type, filterClass.responds(to: factory),
    let filter = filterClass.perform(factory, with: GlassBlur.filterType)?.takeUnretainedValue() as? NSObject,
    let keys = WKValueForKey(filter, "inputKeys") as? [String],
    ([GlassBlur.radiusKey] + GlassBlur.opacityKeys).allSatisfy(keys.contains)
  else { return }
  var filters: [Any] = [filter]
  #expect(blur.patch(&filters, multiplier: 0.5) == nil)
  #expect(WKSetValueForKey(filter, NSNumber(value: 8), GlassBlur.radiusKey))
  for key in GlassBlur.opacityKeys {
    #expect(WKSetValueForKey(filter, NSNumber(value: 0.8), key))
  }
  let child = CALayer()
  root.addSublayer(child)
  child.filters = filters
  let applied = blur.apply(0.5, in: root)
  #expect(applied)
  #expect(root.filters == nil)
  let patched = child.filters?.first as? NSObject
  #expect(patched.flatMap { WKValueForKey($0, GlassBlur.radiusKey) } as? Double == 4)
  // The layer's own copy is recognised as the last write, so a second pass leaves it at 4.
  let reapplied = blur.apply(0.5, in: root)
  #expect(reapplied)
  let again = child.filters?.first as? NSObject
  #expect(again.flatMap { WKValueForKey($0, GlassBlur.radiusKey) } as? Double == 4)
}

@MainActor @Test func pillAndCardKeepMatchingBlurThroughPreviewFocusAndSearch() async throws {
  _ = NSApplication.shared
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  try Configuration().save(at: model.store.url)
  let controller = PaletteController(model: model)
  let panel = controller.panel
  panel.appearance = NSAppearance(named: .aqua)
  let navigator = model.navigator
  let address = try #require(Address(url: URL(string: "wicket://settings?input=appearance")!))
  controller.show(orderFront: false, listen: false) { navigator.go(address) }
  let root = try #require(panel.contentView)

  func glassFilters(in layer: CALayer) -> [NSObject] {
    (layer.filters ?? []).compactMap { $0 as? NSObject }
      .filter { WKValueForKey($0, "type") as? String == GlassBlur.filterType }
      + (layer.sublayers ?? []).flatMap(glassFilters)
  }

  func expectBlur(_ multiplier: Double) async {
    #expect(
      await eventually {
        root.layoutSubtreeIfNeeded()
        let filters = root.layer.map(glassFilters) ?? []
        return filters.count == 2
          && filters.allSatisfy { filter in
            WKValueForKey(filter, GlassBlur.radiusKey) as? Double == 5 * multiplier
              && GlassBlur.opacityKeys.allSatisfy { key in
                guard let mix = WKValueForKey(filter, key) as? Double else { return false }
                return abs(mix - 0.8) < 0.001
              }
          }
      }, "Both backdrop filters should use the full card's blur mix at \(multiplier)×")
  }

  await expectBlur(1)
  let turn = navigator.pageTurn
  for multiplier in [0.0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2] {
    navigator.changeField(.init(name: "blur", value: Field.wire(multiplier), phase: .preview), turn: turn)
    await expectBlur(multiplier)
  }
  navigator.changeField(.init(name: "blur", value: "2", phase: .commit), turn: turn)
  #expect(model.configuration.blur == 2)
  await expectBlur(2)

  navigator.changeField(.init(name: "opacity", value: "1", phase: .preview), turn: turn)
  #expect(
    await eventually {
      root.layoutSubtreeIfNeeded()
      return root.layer.map(glassFilters)?.isEmpty == true
    })
  navigator.changeField(.init(name: "opacity", value: "0", phase: .commit), turn: turn)
  await expectBlur(2)

  #expect(panel.makeFirstResponder(nil))
  await expectBlur(2)
  let search = try #require(panel.field)
  #expect(panel.makeFirstResponder(search))
  await expectBlur(2)
  navigator.input = "blur"
  #expect(
    await eventually {
      root.layoutSubtreeIfNeeded()
      return search.stringValue == "blur"
    })
  await expectBlur(2)
  #expect(!panel.isVisible)
}
