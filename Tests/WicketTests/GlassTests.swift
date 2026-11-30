import AppKit
import Foundation
import SwiftUI
import Testing

@testable import WicketApp

@Test func glassSettingsDefaultsAndDecoding() throws {
  let defaults = try JSONDecoder().decode(Configuration.self, from: Data("{}".utf8))
  #expect(defaults.appearance == .system && defaults.opacity == 0)
  let set = try JSONDecoder().decode(
    Configuration.self, from: Data(#"{"appearance":"dark","opacity":1}"#.utf8))
  #expect(set.appearance == .dark && set.opacity == 1)
  #expect(Configuration.Appearance.light.nsAppearance?.name == .aqua)
  #expect(Configuration.Appearance.system.nsAppearance == nil)
}

@Test func increaseContrastRimFadesInAsOpacityCoversTheGlassRim() {
  typealias Surface = GlassSurface<EmptyView>
  #expect(Surface.contrastRim(opacity: 0, drawsGlass: true) == 0)
  #expect(Surface.contrastRim(opacity: 0.9, drawsGlass: true) == 0.9)
  #expect(Surface.contrastRim(opacity: 1, drawsGlass: true) == 1)
  #expect(Surface.contrastRim(opacity: 0, drawsGlass: false) == 1)
}

@MainActor @Test func pillAndCardHostInteractiveContentInTheirGlassAtEveryOpacity() async throws {
  _ = NSApplication.shared
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  try Configuration().save(at: model.store.url)
  let controller = PaletteController(model: model)
  let panel = controller.panel
  let navigator = model.navigator
  let address = try #require(Address(url: URL(string: "wicket://settings?input=appearance")!))
  controller.show(orderFront: false, listen: false) { navigator.go(address) }
  let root = try #require(panel.contentView)

  func glassViews(in view: NSView) -> [NSGlassEffectView] {
    view.subviews.flatMap { ($0 as? NSGlassEffectView).map { [$0] } ?? glassViews(in: $0) }
  }
  func expectGlass() throws {
    let surfaces = glassViews(in: root)
    try #require(surfaces.count == 2)
    let pill = try #require(surfaces.first { $0.cornerRadius == PaletteLayout.searchRadius })
    let card = try #require(surfaces.first { $0.cornerRadius == PaletteLayout.cardRadius })
    for surface in surfaces {
      #expect(surface.style == .regular && surface.tintColor == nil)
      #expect(surface.frame.width == PaletteLayout.pageWidth)
    }
    #expect(pill.frame.height == PaletteLayout.search)
    #expect(
      card.frame.height
        == PaletteLayout.cardHeight(
          controller.presentation, answer: controller.renderer.height, cap: controller.renderer.cap))
    #expect(
      pill.convert(pill.bounds, to: nil).minY - card.convert(card.bounds, to: nil).maxY == PaletteLayout.gap)

    let search = try #require(panel.field)
    let pillContent = try #require(pill.contentView)
    #expect(search.isDescendant(of: pillContent) && search.window === panel)
    #expect(search.focusRingType == .none && !search.drawsBackground && !search.allowsVibrancy)
    // Not the glass's vibrant appearance, whose opaque placeholder grey is unreadable without vibrancy.
    var placeholderAlpha: CGFloat = 1
    search.effectiveAppearance.performAsCurrentDrawingAppearance {
      placeholderAlpha = NSColor.placeholderTextColor.usingColorSpace(.sRGB)?.alphaComponent ?? 1
    }
    #expect(placeholderAlpha < 1)
    let searchCenter = NSPoint(x: search.bounds.midX, y: search.bounds.midY)
    #expect(root.hitTest(search.convert(searchCenter, to: root.superview))?.isDescendant(of: search) == true)

    let cardContent = try #require(card.contentView)
    let cardCenter = NSPoint(x: card.bounds.midX, y: card.bounds.midY)
    #expect(
      root.hitTest(card.convert(cardCenter, to: root.superview))?.isDescendant(of: cardContent) == true)
  }

  try expectGlass()
  // The glass stays at 100% Opacity, so its shadow and rim don't jump between 90% and 100%.
  let turn = navigator.pageTurn
  navigator.changeField(.init(name: "opacity", value: "1", phase: .preview), turn: turn)
  #expect(controller.presentation.surfaceStyle?.opacity == 1)
  try expectGlass()
  navigator.changeField(.init(name: "opacity", value: "0", phase: .commit), turn: turn)
  #expect(model.configuration.opacity == 0)
  try expectGlass()
  #expect(!panel.isVisible)
  await controller.finish()
}

@MainActor @Test(arguments: [Configuration.Appearance.light, .dark])
func appearancePickerKeepsItsAquaAppearanceThroughOpacityChanges(mode: Configuration.Appearance) async throws
{
  _ = NSApplication.shared
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  var settings = Configuration()
  settings.appearance = mode
  try settings.save(at: model.store.url)
  model.store.load()
  let panel = CapturePanel()
  panel.appearance = mode.nsAppearance
  let controller = PaletteController(model: model, panel: panel)
  let navigator = model.navigator
  controller.show(orderFront: false, listen: false) { navigator.go(SettingsCommand.address("appearance")) }
  let root = try #require(panel.contentView)
  let appearances: [NSAppearance.Name] =
    mode == .dark
    ? [.darkAqua, .accessibilityHighContrastDarkAqua] : [.aqua, .accessibilityHighContrastAqua]

  func picker(in view: NSView) -> NSSegmentedControl? {
    if let control = view as? NSSegmentedControl, control.segmentCount == 3,
      control.label(forSegment: 0) == "System"
    {
      return control
    }
    return view.subviews.lazy.compactMap(picker(in:)).first
  }
  func expectPicker() throws {
    root.layoutSubtreeIfNeeded()
    let control = try #require(picker(in: root))
    try #require(control.selectedSegment == (mode == .dark ? 2 : 1))
    #expect(control.label(forSegment: control.selectedSegment) == mode.rawValue.capitalized)
    #expect(appearances.contains(control.effectiveAppearance.name))
    #expect(!control.allowsVibrancy)
  }

  try expectPicker()
  let turn = navigator.pageTurn
  for value in ["0.2", "0.5", "0.8"] {
    navigator.changeField(.init(name: "opacity", value: value, phase: .preview), turn: turn)
    #expect(controller.presentation.surfaceStyle?.opacity == Double(value))
    #expect(model.configuration.opacity == 0)
    try expectPicker()
  }
  navigator.changeField(.init(name: "opacity", value: "0.8", phase: .commit), turn: turn)
  #expect(model.configuration.opacity == 0.8)
  try expectPicker()
  await controller.finish()
}
