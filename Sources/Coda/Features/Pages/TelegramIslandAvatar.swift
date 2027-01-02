#if os(iOS)
import SwiftUI
import UIKit

/// The profile avatar shrinking toward the Dynamic Island. No black neck
/// or capsule is drawn: the island's position is an estimate with no
/// public API, so a drawn neck lands beside the real island whenever the
/// estimate is off (expanded live activities, Face ID, other models).
/// The avatar simply shrinks, softens and fades as it reaches the island.
struct TelegramIslandAvatar: View {
    /// Top safe area inset on Dynamic Island phones in portrait, else nil.
    /// Landscape, split view and non-key windows never report an island.
    static var islandInset: CGFloat? {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              scene.interfaceOrientation.isPortrait,
              let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first
        else { return nil }
        let inset = window.safeAreaInsets.top
        return inset >= 51 ? inset : nil
    }

    let url: URL?
    let inset: CGFloat
    /// Upward scroll from rest, in points.
    let offset: CGFloat
    /// Pull-down from rest, in points.
    let pull: CGFloat
    /// Global minY of the hosting view.
    let hostTop: CGFloat
    let width: CGFloat
    var diameter: CGFloat = 100
    var restCentre: CGFloat = 135
    var reduceMotion = false
    let onTap: () -> Void

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    var body: some View {
        // Island centre is roughly 29.5pt from the top on these phones;
        // the avatar fades out before it would need to match exactly.
        let islandMidY = max(29.5, inset - 29.5)
        let p = clamp(offset / 120)
        let size = diameter * (1 - 0.62 * p) * (1 + min(pull, 90) / 450)
        let y = max(islandMidY, restCentre - offset + 14 * p + pull * 0.6)
        let canvasHeight = inset + 220

        CachedAsyncImage(url: url, animated: false, immediate: true) {
            ZStack {
                Rectangle().fill(Color(.secondarySystemBackground))
                Image(systemName: "person.fill")
                    .font(.system(size: diameter * 0.42))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .background(Color(.secondarySystemBackground))
        .clipShape(Circle())
        // A little softening late in the travel, never a black overlay:
        // the face must not turn into a black blob before it arrives.
        .blur(radius: reduceMotion ? 0 : 4 * clamp((p - 0.55) / 0.45))
        .opacity(1 - clamp((p - 0.78) / 0.22))
        .position(x: width / 2, y: y)
        .frame(width: width, height: canvasHeight)
        .offset(y: -hostTop)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
