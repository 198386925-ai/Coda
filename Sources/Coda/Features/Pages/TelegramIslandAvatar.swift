#if os(iOS)
import SwiftUI
import UIKit

/// Telegram's profile avatar collapse into the Dynamic Island.
/// Numbers follow Telegram-iOS `PeerInfoHeaderNode` / `DynamicIslandBlurNode`;
/// the liquid neck is a blur + alpha-threshold metaball instead of its Lottie mask.
struct TelegramIslandAvatar: View {
    static let diameter: CGFloat = 100

    /// Top safe area inset on Dynamic Island phones in portrait, else nil.
    static var islandInset: CGFloat? {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        let inset = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 0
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
    let onTap: () -> Void

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    var body: some View {
        // Island: 126 x 37, 11pt from the top (14pt on the 62pt-inset phones).
        let island = CGRect(x: width / 2 - 63, y: max(11, inset - 48), width: 126, height: 37)
        let p = clamp(offset / 120)
        let f = clamp(offset / 126)
        let tail = clamp((p - 0.75) / 0.25)
        let size = Self.diameter * (1 - 0.45 * f) * (1 - 0.5 * tail) * (1 + min(pull, 90) / 450)
        let y = max(island.midY, inset + 72 - offset + 10 * f + pull * 0.6)
        let circle = CGRect(x: width / 2 - size / 2, y: y - size / 2, width: size, height: size)
        let fade = clamp(-0.25 + 1.55 * p)
        let merging = p > 0.03
        let canvasHeight = inset + 220

        ZStack {
            if merging {
                Canvas { context, _ in
                    context.addFilter(.alphaThreshold(min: 0.5, color: .black))
                    context.addFilter(.blur(radius: 8))
                    context.drawLayer { layer in
                        layer.fill(Path(roundedRect: island, cornerRadius: island.height / 2), with: .color(.black))
                        // Nothing of the avatar shows above the island.
                        layer.clip(to: Path(CGRect(x: 0, y: island.midY, width: width, height: canvasHeight)))
                        layer.fill(Path(ellipseIn: circle), with: .color(.black))
                    }
                }
                .frame(width: width, height: canvasHeight)
                .allowsHitTesting(false)
            }

            CachedAsyncImage(url: url) {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFill().foregroundStyle(.secondary)
            }
            .frame(width: size, height: size)
            .blur(radius: 10 * clamp(-0.1 + 1.1 * p))
            .overlay(Color.black.opacity(fade))
            .overlay(LinearGradient(colors: [.black.opacity(p), .clear], startPoint: .top, endPoint: .center))
            .clipShape(Circle())
            .contentShape(Circle())
            .onTapGesture(perform: onTap)
            .allowsHitTesting(p < 0.1)
            .position(x: width / 2, y: y)
            .frame(width: width, height: canvasHeight)
            .mask(alignment: .bottom) {
                Rectangle().frame(height: canvasHeight - (merging ? island.midY : 0))
            }
            .opacity(1 - clamp((p - 0.92) / 0.08))
        }
        .frame(width: width, height: canvasHeight)
        // Canvas coordinates are screen coordinates: pin its top to screen y 0.
        .offset(y: -hostTop)
    }
}
#endif
