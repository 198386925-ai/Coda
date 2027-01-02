#if os(iOS)
import SwiftUI
import UIKit

/// Telegram-iOS profile screen: rests on the centred round avatar, pull down
/// springs it into the full-width cover, scroll up springs it back and then
/// sucks the avatar into the Dynamic Island, locking the name into the bar.
struct TelegramProfilePage<Footer: View>: View {
    let entries: [LibraryAccountEntry]
    let rows: [[TelegramRow]]
    let onSettings: () -> Void
    let onLogin: () -> Void
    @ViewBuilder let footer: () -> Footer

    @State private var scroll: CGFloat = 0
    @State private var nameWidth: CGFloat = 0
    @State private var expanded = false
    /// Cover just collapsed: rest on the round avatar before any island suck.
    @State private var lockToAvatar = false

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
                        .frame(width: width, height: expanded ? width : 300, alignment: .top)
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
                    // Enough room to collapse the header even with little content.
                    .frame(minHeight: max(outer.size.height + inset - 140, 0), alignment: .top)
                }
                .background(GeometryReader { geo in
                    Color.clear.preference(key: TelegramScrollKey.self,
                                           value: -geo.frame(in: .named("telegram")).minY)
                })
            }
            .coordinateSpace(name: "telegram")
            .onPreferenceChange(TelegramScrollKey.self) { value in
                scroll = value
                if value < -40, !expanded, url != nil {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    setExpanded(true)
                } else if value > 20, expanded {
                    // First lock onto the centred round avatar; only the
                    // next scroll up from there sucks it into the island.
                    lockToAvatar = true
                    setExpanded(false)
                }
                if lockToAvatar, value <= 1 { lockToAvatar = false }
            }
            .modifier(TelegramSnapping(enabled: !expanded, lockToAvatar: lockToAvatar))
            .ignoresSafeArea(edges: .top)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(.spring(response: 0.38, dampingFraction: 0.84)) { expanded = value }
    }

    private func header(inset: CGFloat, width: CGFloat) -> some View {
        let up = max(scroll, 0)
        let pull = max(-scroll, 0)
        let bar = inset + 44
        let cover: CGFloat = expanded ? 1 : 0
        let suck = expanded || lockToAvatar ? 0 : up
        let height = max(bar, expanded ? width - scroll : 300 - suck + pull)
        let shrink = clamp((suck - 80) / 46)
        // Round avatar: diameter 120, centre 135, as measured.
        let round = 120 * (1 + min(pull, 90) / 450)
        let avatarSize = expanded ? width : round
        let avatarHeight = expanded ? height : round
        let avatarY = expanded ? height / 2 : 135 - suck + pull * 0.6
        // Locked name centre matches the settings button centre (86).
        let nameY = expanded ? height - 46 : max(86, 222 - suck + pull * 0.6)
        let subtitleY = expanded ? height - 21 : 250 - suck + pull * 0.6
        let island = TelegramIslandAvatar.islandInset
        let sucking = !expanded && suck > 3 && island != nil
        let fade = island == nil ? 1 - clamp(suck / 60) : 1
        // Name sits bottom-left on the cover, centred under the round avatar.
        let nameX = lerp(width / 2, 16 + nameWidth / 2, cover)

        return ZStack(alignment: .top) {
            // No opaque slab behind the header: it flashed a grey layer
            // over the shortcut row while the cover collapsed. Only the
            // locked bar gets a backdrop, fading in with the shrink.
            Color(.systemGroupedBackground)
                .frame(height: max(bar, 116))
                .opacity(shrink)

            if sucking, let island {
                TelegramIslandAvatar(url: url, inset: island, offset: suck, pull: 0,
                                     hostTop: 0, width: width) {}
            } else {
                CachedAsyncImage(url: url) {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable().scaledToFill().foregroundStyle(.secondary)
                }
                .frame(width: avatarSize, height: avatarHeight)
                .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : round / 2, style: .circular))
                .overlay {
                    // Telegram cover gradient: light shade at the top for
                    // the buttons, deepening smoothly to the name at the
                    // bottom.
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.28), location: 0),
                        .init(color: .clear, location: 0.32),
                        .init(color: .black.opacity(0.10), location: 0.58),
                        .init(color: .black.opacity(0.42), location: 0.82),
                        .init(color: .black.opacity(0.70), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                        .opacity(cover)
                        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : round / 2, style: .circular))
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onTapGesture { if url != nil { setExpanded(!expanded) } }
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

            // Settings: diameter 44 (smaller than Telegram's 52 edit
            // button), centre 86 from the top, 16 from the right.
            Button(action: onSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 44, height: 44)
                    .compatGlass(interactive: true, in: Circle())
            }
            .foregroundStyle(expanded ? Color.white : Theme.accent)
            .accessibilityLabel("设置")
            .position(x: width - 16 - 22, y: 86)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// One row of round shortcut buttons with labels: diameter 52,
    /// 36pt side margins and 17pt spacing on a 430pt screen.
    private func shortcutRow(width: CGFloat) -> some View {
        let items = rows.flatMap { $0 }
        let diameter = min(52, (width - 72 - 17 * CGFloat(items.count - 1)) / CGFloat(items.count))
        let spacing = max(6, (width - 72 - diameter * CGFloat(items.count)) / CGFloat(max(items.count - 1, 1)))
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(items) { item in
                Button(action: item.action) {
                    VStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 21 * diameter / 52, weight: .regular))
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

/// Never rest half-collapsed: settle on the avatar or on the locked bar.
private struct TelegramSnapping: ViewModifier {
    let enabled: Bool
    let lockToAvatar: Bool

    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.scrollTargetBehavior(Behavior(enabled: enabled, lockToAvatar: lockToAvatar))
        } else {
            content
        }
    }

    @available(iOS 17, *)
    private struct Behavior: ScrollTargetBehavior {
        let enabled: Bool
        let lockToAvatar: Bool

        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            let y = target.rect.minY
            // Just collapsed from the cover: settle on the round avatar
            // first, however hard the fling. The next scroll up is the
            // one that locks onto the island bar.
            if lockToAvatar {
                if y > 0 { target.rect.origin.y = 0 }
            } else if enabled, y > 0, y < 160 {
                target.rect.origin.y = y < 70 ? 0 : 160
            }
        }
    }
}

private struct TelegramScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
#endif
