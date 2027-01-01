#if os(iOS)
import SwiftUI
import UIKit

/// Telegram's profile avatar collapse into the Dynamic Island.
/// Numbers follow Telegram-iOS `PeerInfoHeaderNode` / `DynamicIslandBlurNode`.
/// No liquid neck / black blob: the avatar simply shrinks, rises and
/// fades into the island (the black shadow was removed on device).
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
    /// Cover expansion 0...1, latched by the host after release.
    let expand: CGFloat
    /// Global minY of the hosting view.
    let hostTop: CGFloat
    let width: CGFloat
    let onTap: () -> Void

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    static var screenHeight: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds.height ?? 852
    }
    static func canvasHeight(inset: CGFloat) -> CGFloat { max(inset + 220, screenHeight) }

    var body: some View {
        // Island: 126 x 37, 11pt from the top (14pt on the 62pt-inset phones).
        let islandMidY = max(11, inset - 48) + 18.5
        let p = clamp(offset / 120)
        let f = clamp(offset / 126)
        let tail = clamp((p - 0.75) / 0.25)
        // Native Telegram pull-down: the round avatar itself expands
        // into a cover photo over the top half of the screen only,
        // ending above the name (not full-screen). The host latches
        // `expand` open after release; scrolling up collapses it.
        let expand = clamp(expand)
        let screenH = Self.screenHeight
        let coverTargetH = screenH * 0.46
        let size = Self.diameter * (1 - 0.45 * f) * (1 - 0.5 * tail)
        let coverW = size + (width - size) * expand
        let coverH = size + (coverTargetH - size) * expand
        let corner = (size / 2) * (1 - expand)
        let restY = inset + 72
        let y = max(islandMidY, restY - offset + 10 * f + (coverTargetH / 2 - restY) * expand)
        let merging = p > 0.03
        let canvasHeight = Self.canvasHeight(inset: inset)

        ZStack {
            CachedAsyncImage(url: url) {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFill().foregroundStyle(.secondary)
            }
            .frame(width: coverW, height: coverH)
            // Cover bottom fades into the page like Telegram, so the
            // name riding down over it stays readable.
            .overlay(LinearGradient(
                stops: [.init(color: .clear, location: 0.68),
                        .init(color: Color(.systemBackground).opacity(0.55 * expand), location: 0.88),
                        .init(color: Color(.systemBackground).opacity(expand), location: 0.96)],
                startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .contentShape(RoundedRectangle(cornerRadius: corner))
            .onTapGesture(perform: onTap)
            .allowsHitTesting(p < 0.1 && pull < 10 && expand < 0.1)
            .position(x: width / 2, y: y)
            .frame(width: width, height: canvasHeight)
            .mask(alignment: .bottom) {
                Rectangle().frame(height: canvasHeight - (merging ? islandMidY : 0))
            }
            .opacity(1 - clamp((p - 0.92) / 0.08))
        }
        .frame(width: width, height: canvasHeight)
        // Coordinates are screen coordinates: pin the top to screen y 0.
        .offset(y: -hostTop)
    }
}
#endif
