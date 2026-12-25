import SwiftUI

extension View {
  /// Draws a Command Palette's panel in glass with its frame's shadow.
  public func paletteGlass(
    _ glass: Glass = .regular, cornerRadius: CGFloat, scale: CGFloat = 1
  ) -> some View {
    modifier(PaletteGlass(glass: glass, cornerRadius: cornerRadius, scale: scale))
  }
}

private struct PaletteGlass: ViewModifier {
  let glass: Glass
  let cornerRadius: CGFloat
  let scale: CGFloat
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    content
      .glassEffect(glass, in: shape)
      // The glass's own shadow is lighter below a short panel, so only its 1pt rim stays (#4667).
      .clipShape(shape.inset(by: -1))
      // A radius of 3/8 of the frame's 24pt blur draws its fall-off.
      .shadow(
        color: MailColors(scheme: scheme).macMenuGlassShadow, radius: 9 * scale, y: 8 * scale)
  }
}
