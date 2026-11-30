import AppKit
import Foundation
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

@MainActor @Test func glassIsUntintedRegularGlassThatIgnoresClicks() {
  let glass = GlassSlabView()
  #expect(glass.style == .regular && glass.tintColor == nil)
  #expect(glass.hitTest(.zero) == nil)
}

@Test func increaseContrastRimFadesInAsOpacityCoversTheGlassRim() {
  #expect(GlassSurface.contrastRim(opacity: 0, drawsGlass: true) == 0)
  #expect(GlassSurface.contrastRim(opacity: 0.9, drawsGlass: true) == 0.9)
  #expect(GlassSurface.contrastRim(opacity: 1, drawsGlass: true) == 1)
  #expect(GlassSurface.contrastRim(opacity: 0, drawsGlass: false) == 1)
}

@MainActor @Test func pillAndCardKeepTheirGlassAtEveryOpacity() async throws {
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

  func glassViews(in view: NSView) -> [GlassSlabView] {
    view.subviews.flatMap { ($0 as? GlassSlabView).map { [$0] } ?? glassViews(in: $0) }
  }
  func expectGlass() async {
    #expect(
      await eventually {
        root.layoutSubtreeIfNeeded()
        return glassViews(in: root).count == 2
      }, "The pill and the card should both be glass")
  }

  await expectGlass()
  // The glass stays at 100% Opacity, so its shadow and rim don't jump between 90% and 100%.
  let turn = navigator.pageTurn
  navigator.changeField(.init(name: "opacity", value: "1", phase: .preview), turn: turn)
  #expect(controller.presentation.surfaceStyle?.opacity == 1)
  await expectGlass()
  navigator.changeField(.init(name: "opacity", value: "0", phase: .commit), turn: turn)
  #expect(model.configuration.opacity == 0)
  await expectGlass()
  #expect(!panel.isVisible)
}
