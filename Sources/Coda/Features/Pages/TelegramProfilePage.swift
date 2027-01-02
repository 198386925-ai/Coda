#if os(iOS)
import SwiftUI
import UIKit

/// Telegram-iOS profile screen. Scroll sequence: big cover first, scrolling
/// up shrinks it into the centred round avatar, scrolling further sucks the
/// avatar into the Dynamic Island and locks the name into the bar.
struct TelegramProfilePage<Footer: View>: View {
    let entries: [LibraryAccountEntry]
    let rows: [[TelegramRow]]
    let onSettings: () -> Void
    let onLogin: () -> Void
    @ViewBuilder let footer: () -> Footer

    @State private var scroll: CGFloat = 0
    @State private var nameWidth: CGFloat = 0

    private var url: URL? { entries.first?.avatarURL.flatMap(URL.init(string:)) }

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    var body: some View {
        GeometryReader { outer in
            let inset = outer.safeAreaInsets.top
            let width = outer.size.width

            ScrollView {
                VStack(spacing: 0) {
                    header(inset: inset, width: width)
                        .frame(width: width, height: url == nil ? 300 : width, alignment: .top)
                        // Pinned to the top of the screen.
                        .offset(y: scroll)
                        .zIndex(1)
                    VStack(spacing: 24) {
                        shortcutRow(width: width)
                        footer()
                        PlayerClearanceSpacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                }
                .background(GeometryReader { geo in
                    Color.clear.preference(key: TelegramScrollKey.self,
                                           value: -geo.frame(in: .named("telegram")).minY)
                })
            }
            .coordinateSpace(name: "telegram")
            .onPreferenceChange(TelegramScrollKey.self) { scroll = $0 }
            .ignoresSafeArea(edges: .top)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func header(inset: CGFloat, width: CGFloat) -> some View {
        let up = max(scroll, 0)
        let pull = max(-scroll, 0)
        let bar = inset + 44
        // Cover (full width square) shrinks to the round-avatar header.
        let coverTravel = max(width - 300, 80)
        let cover = url == nil ? 0 : clamp(1 - up / coverTravel)
        let suck = max(up - coverTravel, 0)
        let height = max(bar, (url == nil ? 300 : width) - up + pull)
        let shrink = clamp((suck - 80) / 46)
        // Round avatar: diameter 120, top 75 (centre 135), as measured.
        let avatarSize = lerp(120, width, cover)
        let avatarHeight = lerp(120, height, cover)
        let avatarY = lerp(135, height / 2, cover)
        let nameY = max(inset + 16, lerp(222, height - 46, cover) - suck)
        let subtitleY = lerp(250, height - 21, cover) - suck
        let island = TelegramIslandAvatar.islandInset
        let sucking = cover == 0 && suck > 3 && island != nil
        let fade = island == nil ? 1 - clamp(suck / 60) : 1
        // Name sits bottom-left on the cover, centred under the round avatar.
        let nameX = lerp(width / 2, 16 + nameWidth / 2, cover)

        return ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
                .frame(height: height)

            if sucking, let island {
                TelegramIslandAvatar(url: url, inset: island, offset: suck, pull: 0,
                                     hostTop: 0, width: width) {}
            } else {
                CachedAsyncImage(url: url) {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable().scaledToFill().foregroundStyle(.secondary)
                }
                .frame(width: avatarSize, height: avatarHeight)
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.35), .clear, .clear, .black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom)
                        .opacity(cover)
                }
                .clipShape(RoundedRectangle(cornerRadius: lerp(60, 0, cover), style: .circular))
                .position(x: width / 2, y: avatarY)
                .frame(height: height)
                .opacity(fade)
            }

            Group {
                if let entry = entries.first {
                    Text(entry.nickname)
                } else {
                    Button("登录 Yowave", action: onLogin)
                }
            }
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(cover > 0.5 ? Color.white : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .background(GeometryReader { geo in
                Color.clear.onAppear { nameWidth = geo.size.width }
                    .onChange(of: geo.size.width) { nameWidth = $0 }
            })
            .frame(width: width - (shrink > 0 ? 150 : 32))
            .scaleEffect(1 - shrink * (1 - 17 / 28))
            .position(x: shrink > 0 ? width / 2 : nameX, y: nameY)

            HStack(spacing: 6) {
                ForEach(entries) { PlatformMark(provider: $0.provider, size: 18 - 3 * cover) }
                if cover > 0 {
                    Text(entries.isEmpty ? "Yowave" : entries.map(\.provider.name).joined(separator: " · "))
                        .lineLimit(1)
                        .opacity(cover)
                }
            }
            .font(.system(size: 16))
            .foregroundStyle(cover > 0.5 ? Color.white.opacity(0.8) : Color.secondary)
            .frame(width: width - 32, alignment: cover > 0.5 ? .leading : .center)
            .scaleEffect(1 - shrink * 0.19)
            .opacity(1 - shrink)
            .position(x: width / 2, y: subtitleY)

            // Settings: diameter 52, centre 86 from the top, 16 from the right,
            // where Telegram puts its edit button.
            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 22, weight: .medium))
                    .frame(width: 52, height: 52)
                    .compatGlass(interactive: true, in: Circle())
            }
            .foregroundStyle(Theme.accent)
            .accessibilityLabel("设置")
            .position(x: width - 16 - 26, y: 86)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// One row of round shortcut buttons with labels: diameter 58,
    /// 36pt side margins and 17pt spacing on a 430pt screen.
    private func shortcutRow(width: CGFloat) -> some View {
        let items = rows.flatMap { $0 }
        let diameter = min(58, (width - 72 - 17 * CGFloat(items.count - 1)) / CGFloat(items.count))
        let spacing = max(6, (width - 72 - diameter * CGFloat(items.count)) / CGFloat(max(items.count - 1, 1)))
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(items) { item in
                Button(action: item.action) {
                    VStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 24 * diameter / 58, weight: .regular))
                            .foregroundStyle(.primary)
                            .frame(width: diameter, height: diameter)
                            .compatGlass(interactive: true, in: Circle())
                        Text(item.title)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(width: diameter)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(item.disabled)
                .opacity(item.disabled ? 0.4 : 1)
            }
        }
        .padding(.horizontal, 20)
    }

}

struct TelegramRow: Identifiable {
    let title: String
    let icon: String
    let color: Color
    var disabled = false
    let action: () -> Void
    var id: String { title }
}

private struct TelegramScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
#endif
