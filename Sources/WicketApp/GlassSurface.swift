import AppKit
import SwiftUI

/// Apple's regular glass hosts the content for system vibrancy. Opacity covers the backdrop while
/// keeping the system's shadow and accessibility treatments.
struct GlassSurface<Content: View>: View {
  let radius: CGFloat
  let opacity: Double
  var drawsGlass = true
  @ViewBuilder let content: Content
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    if drawsGlass {
      GlassHost(radius: radius, content: backedContent.environment(\.colorScheme, scheme))
    } else {
      backedContent
    }
  }

  private var backedContent: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    // The backdrop isn't available offscreen; approximate the glass in captures.
    let coverage = drawsGlass ? opacity : 0.85 + 0.15 * opacity
    return
      content
      .background {
        shape.fill(Color(nsColor: .windowBackgroundColor).opacity(coverage)).allowsHitTesting(false)
      }
      .overlay {
        if contrast == .increased {
          shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            .opacity(Self.contrastRim(opacity: opacity, drawsGlass: drawsGlass))
            .allowsHitTesting(false)
        }
      }
  }

  /// With Increase Contrast, the Opacity layer covers the glass's own rim, so a separator fades in as
  /// much as the rim is covered; at 0% only the glass's rim shows, avoiding a double line.
  nonisolated static func contrastRim(opacity: Double, drawsGlass: Bool) -> Double {
    drawsGlass ? min(1, max(0, opacity)) : 1
  }
}

private struct GlassHost<Content: View>: NSViewRepresentable {
  let radius: CGFloat
  let content: Content

  func makeNSView(context: Context) -> NSGlassEffectView {
    let glass = NSGlassEffectView()
    glass.style = .regular
    let host = NSHostingView(rootView: content)
    host.sizingOptions = []
    glass.contentView = host
    return glass
  }

  func updateNSView(_ glass: NSGlassEffectView, context: Context) {
    glass.cornerRadius = radius
    (glass.contentView as? NSHostingView<Content>)?.rootView = content
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView glass: NSGlassEffectView, context: Context)
    -> CGSize?
  {
    // The panel already measured its page and proposes the surface's frame.
    if let width = proposal.width, let height = proposal.height {
      return CGSize(width: width, height: height)
    }
    guard let size = glass.contentView?.fittingSize else { return nil }
    return CGSize(width: proposal.width ?? size.width, height: proposal.height ?? size.height)
  }
}
