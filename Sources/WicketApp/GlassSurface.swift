import AppKit
import SwiftUI

/// Apple's regular glass with an Opacity layer over it. The glass keeps the system's own blur, shadow,
/// Reduce Transparency treatment and Increase Contrast rim.
struct GlassSurface: View {
  let radius: CGFloat
  let opacity: Double
  var drawsGlass = true
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    Group {
      if drawsGlass {
        // Opacity is a plain layer over untinted glass at every value, 100% included, so the slider only
        // changes how much backdrop shows: the glass lifts its own tint colour toward white.
        GlassSlab(radius: radius)
          .overlay { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(opacity)) }
      } else {
        // The backdrop isn't available offscreen; approximate the glass.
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

/// Regular AppKit glass behind the panel content; it never takes clicks.
private struct GlassSlab: NSViewRepresentable {
  let radius: CGFloat
  func makeNSView(context: Context) -> GlassSlabView { GlassSlabView() }
  func updateNSView(_ view: GlassSlabView, context: Context) { view.cornerRadius = radius }
}

final class GlassSlabView: NSGlassEffectView {
  init() {
    super.init(frame: .zero)
    style = .regular
  }
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
