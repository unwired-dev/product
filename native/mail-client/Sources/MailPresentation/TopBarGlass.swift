#if os(iOS)
  import SwiftUI
  import UIKit

  /// Gives the buttons of iPhone's system bars `glassTint`, as the glass the app draws has. Nothing
  /// tints the glass of the system's Back, so Back gets a background image that shades it to the
  /// same color. iPad keeps the system's glass.
  public enum TopBarGlass {
    /// Shades every Back that is only a chevron. `UIBarButtonItem.appearance()` would miss a page
    /// that is pushed later.
    public static func install() {
      guard UIDevice.current.userInterfaceIdiom == .phone else { return }
      let bar = UINavigationBarAppearance()
      bar.backButtonAppearance.normal.backgroundImage = shade()
      UINavigationBar.appearance().standardAppearance = bar
    }

    /// The system insets the image of a Back that has content beside its chevron, so `outset`
    /// brings it to the glass's edges.
    static func shade(outset: UIEdgeInsets = .zero) -> UIImage {
      let size = CGSize(width: 44, height: 44)
      let asset = UIImageAsset()
      let images = [(UIUserInterfaceStyle.light, 0.02), (.dark, 0.57)].map { style, alpha in
        let circle = UIGraphicsImageRenderer(size: size).image { _ in
          UIColor(white: 0, alpha: alpha).setFill()
          UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
        }
        let image = circle.resizableImage(
          withCapInsets: UIEdgeInsets(top: 21, left: 21, bottom: 21, right: 21)
        ).withAlignmentRectInsets(outset)
        // Without its scale the asset returns the image at 1x, three times as large.
        let traits = UITraitCollection {
          $0.userInterfaceStyle = style
          $0.displayScale = image.scale
        }
        asset.register(image, with: traits)
        return asset.image(with: traits)
      }
      return images[0]
    }
  }

  private struct TopBarTint: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
      if UIDevice.current.userInterfaceIdiom == .phone {
        content.buttonStyle(.glassProminent).tint(MailColors(scheme: scheme).glassTint)
      } else {
        content
      }
    }
  }

  extension View {
    /// For a button in a system bar. A plain one keeps the system's own glass whatever its tint.
    public func topBarGlass() -> some View { modifier(TopBarTint()) }
  }
#endif
