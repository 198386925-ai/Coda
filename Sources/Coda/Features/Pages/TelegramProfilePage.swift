#if os(iOS)
import SwiftUI
import UIKit

/// Telegram-iOS profile screen (iPhone): rests on the centred round avatar,
/// pull down springs it into the full-width cover, scrolling up shrinks the
/// cover back onto the round avatar and rests there first; only the next
/// scroll up sucks the avatar toward the Dynamic Island, locking the name
/// into the bar level with the settings button.
struct TelegramProfilePage<Footer: View>: View {
    let entries: [LibraryAccountEntry]
    var guestPlatformNames: [String] = []
    let rows: [[TelegramRow]]
    let onSettings: () -> Void
    let onLogin: () -> Void
    @ViewBuilder let footer: () -> Footer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var subtitleSize: CGFloat = 16
    @ScaledMetric(relativeTo: .caption) private var shortcutLabelSize: CGFloat = 12

    @State private var scroll: CGFloat = 0
    @State private var nameWidth: CGFloat = 0
    @State private var subtitleWidth: CGFloat = 0
    @State private var expanded = false
    /// Cover just collapsed: rest on the round avatar before any island suck.
    @State private var lockToAvatar = false
    /// Brief scroll freeze while the cover springs, so one touch cannot flip
    /// expand/collapse back and forth or drag the list under the avatar.
    @State private var scrollFrozen = false
    @State private var islandActive = false
    @State private var isInteracting = false
    @State private var isIdle = true
    @State private var lastToggle = Date.distantPast
    @State private var islandInset: CGFloat?
    @State private var unlockTask: Task<Void, Never>?

    /// The face shown: the first account that actually has an avatar and a
    /// name, else the first named account, else the first account. A platform
    /// with no avatar no longer hides a later platform's face.
    private var primary: LibraryAccountEntry? {
        entries.first { Self.validAvatarURL($0.avatarURL) != nil && !$0.nickname.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? entries.first { !$0.nickname.trimmingCharacters(in: .whitespaces).isEmpty }
            ?? entries.first
    }

    /// Validated, https-upgraded, CDN-resized avatar (1024 covers the cover;
    /// the decode is bounded instead of taking the 1–2 MB original).
    private var url: URL? {
        primary?.avatarURL.flatMap { Self.validAvatarURL($0) }?.resizedImageURL(1024)
    }

    static func validAvatarURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { return nil }
        return trimmed
    }

    private var identityKey: String {
        "\(primary?.provider.rawValue ?? "none")|\(primary?.nickname ?? "")|\(primary?.avatarURL ?? "")|\(entries.count)"
    }

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }
    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    var body: some View {
        GeometryReader { outer in
            let inset = outer.safeAreaInsets.top
            let leading = outer.safeAreaInsets.leading
            let trailing = outer.safeAreaInsets.trailing
            let width = outer.size.width
            let landscape = width > outer.size.height
            let restHeight = landscape ? inset + 150 : inset + 225
            let coverHeight = landscape ? min(width, outer.size.height * 0.78) : width

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        header(inset: inset, leading: leading, trailing: trailing,
                               width: width, landscape: landscape,
                               restHeight: restHeight, coverHeight: coverHeight) {
                            toggleCover(proxy: proxy)
                        }
                        .frame(width: width, height: expanded ? coverHeight : restHeight, alignment: .top)
                        .offset(y: scroll)
                        .zIndex(1)
                        .id("telegramHeader")
                        VStack(spacing: 24) {
                            shortcutRow(width: width)
                            footer()
                            // Fixed clearance: starting/stopping playback must
                            // not change the page's bottom height.
                            Color.clear.frame(height: 88)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        // Just enough room to lock the bar with little
                        // content, not a screenful of blank scrolling.
                        .frame(minHeight: max(outer.size.height - restHeight + 140, 0), alignment: .top)
                    }
                    .background(GeometryReader { geo in
                        Color.clear.preference(key: TelegramScrollKey.self,
                                               value: -geo.frame(in: .named("telegram")).minY)
                    })
                }
                .coordinateSpace(name: "telegram")
                .scrollDisabled(scrollFrozen)
                .onPreferenceChange(TelegramScrollKey.self) { value in
                    handleScroll(value, coverHeight: coverHeight, restHeight: restHeight, proxy: proxy)
                }
                .modifier(TelegramSnapping(enabled: !expanded, lockToAvatar: lockToAvatar))
                .modifier(TelegramScrollPhase(isInteracting: $isInteracting, isIdle: $isIdle))
                .ignoresSafeArea(edges: .top)
            }
            .onAppear { islandInset = TelegramIslandAvatar.islandInset }
            .onChange(of: outer.size) { _ in islandInset = TelegramIslandAvatar.islandInset }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: identityKey) { _ in
            // A different account starts at rest: no inherited cover, lock
            // or measured name width from the previous face.
            expanded = false
            lockToAvatar = false
            scrollFrozen = false
            islandActive = false
            nameWidth = 0
            subtitleWidth = 0
            unlockTask?.cancel()
        }
        .onDisappear { unlockTask?.cancel() }
    }

    private func handleScroll(_ value: CGFloat, coverHeight: CGFloat, restHeight: CGFloat,
                              proxy: ScrollViewProxy) {
        // Quantised: sub-point jitter must not rebuild the whole page.
        if abs(value - scroll) >= 0.5 || (value <= 1) != (scroll <= 1) {
            scroll = value
        }
        let cooldownOver = Date().timeIntervalSince(lastToggle) > 0.45
        if value < -64, !expanded, cooldownOver, isInteracting || isIdle {
            // A bounce back to the top (decelerating, not interacting) must
            // not spring the cover open; only a real pull does. The deeper
            // threshold also keeps pull-to-refresh from fighting it.
            if isInteracting { expand() }
        } else if expanded, value >= coverHeight - restHeight {
            collapse(proxy: proxy)
        }
        let suck = expanded || lockToAvatar ? 0 : max(value, 0)
        if suck > 14 { islandActive = true }
        if suck < 6 { islandActive = false }
        if lockToAvatar, value <= 2, isIdle {
            lockToAvatar = false
        }
    }

    private func expand() {
        guard !entries.isEmpty else { return }
        lastToggle = Date()
        lockToAvatar = false
        if !reduceMotion { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15)
                                   : .spring(response: 0.38, dampingFraction: 0.82)) {
            expanded = true
        }
        freezeBriefly()
    }

    private func collapse(proxy: ScrollViewProxy) {
        lastToggle = Date()
        lockToAvatar = true
        islandActive = false
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15)
                                   : .spring(response: 0.38, dampingFraction: 0.86)) {
            expanded = false
        }
        freezeBriefly()
        unlockTask?.cancel()
        unlockTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(520))
            guard !Task.isCancelled else { return }
            scrollFrozen = false
            if scroll > 2 {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo("telegramHeader", anchor: .top)
                }
            }
        }
    }

    private func toggleCover(proxy: ScrollViewProxy) {
        guard Date().timeIntervalSince(lastToggle) > 0.3 else { return }
        if entries.isEmpty {
            onLogin()
        } else if expanded {
            // Tapping the cover also rests on the round avatar first; it
            // never jumps straight to the island.
            collapse(proxy: proxy)
        } else {
            expand()
        }
    }

    private func freezeBriefly() {
        scrollFrozen = true
        unlockTask?.cancel()
        unlockTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(480))
            guard !Task.isCancelled else { return }
            scrollFrozen = false
        }
    }

    private func header(inset: CGFloat, leading: CGFloat, trailing: CGFloat,
                        width: CGFloat, landscape: Bool,
                        restHeight: CGFloat, coverHeight: CGFloat,
                        onAvatarTap: @escaping () -> Void) -> some View {
        let up = max(scroll, 0)
        let pull = max(-scroll, 0)
        let barCentre = inset + 27
        let avatarDiameter: CGFloat = landscape ? 72 : 100
        let avatarCentre = inset + (landscape ? 62 : 76)
        let nameRestY = inset + (landscape ? 116 : 149)
        let subtitleRestY = inset + (landscape ? 138 : 175)
        // Cover morph: 0 = full cover, 1 = round avatar at rest.
        let morph = expanded ? clamp(up / max(coverHeight - restHeight, 1)) : 1
        let cover = 1 - morph
        let suck = expanded || lockToAvatar ? 0 : up
        let height = expanded ? max(restHeight, coverHeight - scroll) : max(inset + 54, restHeight - suck + pull)
        let shrink = clamp((suck - 40) / 70)
        let round = avatarDiameter * (1 + min(pull, 90) / 450)
        let avatarSize = expanded ? lerp(coverHeight, round, morph) : round
        let avatarHeight = expanded ? lerp(height, round, morph) : round
        let avatarY = expanded ? lerp(height / 2, avatarCentre, morph)
                               : avatarCentre - suck + pull * 0.6
        let corner = expanded ? lerp(0, round / 2, morph) : round / 2
        let nameY = expanded ? lerp(height - 46, nameRestY, morph)
                             : max(barCentre, nameRestY - suck + pull * 0.6)
        let subtitleY = expanded ? lerp(height - 21, subtitleRestY, morph)
                                 : subtitleRestY - suck + pull * 0.6
        let island = landscape ? nil : islandInset
        let islandBlend = island == nil ? 0 : clamp((suck - 6) / 12)
        let fade = island == nil ? 1 - clamp((suck - 30) / 70) : 1 - islandBlend
        let displayName = primary.map {
            $0.nickname.trimmingCharacters(in: .whitespaces).isEmpty ? $0.provider.name : $0.nickname
        }
        // Name: bottom-left on the cover, centred under the round avatar,
        // width narrowing continuously as it locks into the bar.
        let nameX = lerp(16 + leading + nameWidth / 2, width / 2, morph)
        let nameFrameWidth = lerp(width - 32 - leading - trailing,
                                  max(width - 150 - leading - trailing, 80), shrink)
        let subtitleText = entries.isEmpty
            ? (guestPlatformNames.isEmpty
                ? "Yowave"
                : String(localized: "游客浏览") + " · " + guestPlatformNames.joined(separator: " · "))
            : entries.map(\.provider.name).joined(separator: " · ")
                + (primary?.isStale == true ? " · " + String(localized: "登录可能已失效") : "")
        let subtitleX = lerp(16 + leading + subtitleWidth / 2, width / 2, morph)

        return ZStack(alignment: .top) {
            // Only the locked bar gets a backdrop, fading in with the
            // shrink; it never takes taps from the list under it.
            Color(.systemGroupedBackground)
                .frame(height: inset + 54)
                .opacity(reduceTransparency ? shrink : shrink * 0.92)
                .allowsHitTesting(false)

            if islandBlend > 0, let island {
                TelegramIslandAvatar(url: url, inset: island, offset: suck, pull: pull,
                                     hostTop: 0, width: width,
                                     diameter: avatarDiameter, restCentre: avatarCentre,
                                     reduceMotion: reduceMotion) {}
                    .opacity(islandBlend)
                    .allowsHitTesting(false)
            }

            Button(action: onAvatarTap) {
                CachedAsyncImage(url: url, animated: false, immediate: true) {
                    ZStack {
                        Rectangle().fill(Color(.secondarySystemBackground))
                        Image(systemName: "person.fill")
                            .font(.system(size: avatarDiameter * 0.42))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: avatarSize, height: avatarHeight)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .circular))
                .overlay {
                    // Telegram cover bottom: the photo itself blurs out
                    // toward the name, under the darkening gradient.
                    CachedAsyncImage(url: url, animated: false, immediate: true) {
                        Color.clear
                    }
                    .frame(width: avatarSize, height: avatarHeight)
                    .blur(radius: reduceTransparency ? 0 : 22)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.52),
                            .init(color: .black.opacity(0.55), location: 0.78),
                            .init(color: .black, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .opacity(cover)
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .circular))
                    .allowsHitTesting(false)
                }
                .overlay {
                    // Telegram cover gradient, deep enough at the bottom
                    // that white text stays readable on a pale avatar.
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.34), location: 0),
                        .init(color: .clear, location: 0.30),
                        .init(color: .black.opacity(0.12), location: 0.56),
                        .init(color: .black.opacity(0.48), location: 0.82),
                        .init(color: .black.opacity(0.78), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                        .opacity(cover)
                        .clipShape(RoundedRectangle(cornerRadius: corner, style: .circular))
                        .allowsHitTesting(false)
                }
                .contentShape(expanded && morph < 0.5
                              ? AnyShape(Rectangle())
                              : AnyShape(Circle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entries.isEmpty
                                ? String(localized: "登录 Yowave")
                                : expanded ? String(localized: "收起头像")
                                           : String(localized: "展开头像"))
            .position(x: width / 2, y: avatarY)
            .frame(height: height)
            .opacity(fade)
            .allowsHitTesting(fade > 0.05)

            // Name in both colours crossfading with the cover morph, so it
            // never flips white-on-pale halfway through the animation.
            ZStack {
                nameText(displayName, color: .primary).opacity(morph)
                nameText(displayName, color: .white).opacity(cover)
            }
            .frame(width: nameFrameWidth)
            .scaleEffect(1 - shrink * (1 - 17 / max(nameSize, 1)))
            .position(x: shrink > 0 ? width / 2 : nameX, y: nameY)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(displayName ?? String(localized: "登录 Yowave"))

            HStack(spacing: 6) {
                ForEach(entries) { PlatformMark(provider: $0.provider, size: 18 - 3 * cover) }
                Text(subtitleText)
                    .lineLimit(1)
                    .opacity(max(cover, (primary?.isStale == true || !guestPlatformNames.isEmpty) ? 1 : 0))
                    .frame(width: cover > 0.01 || primary?.isStale == true || !guestPlatformNames.isEmpty ? nil : 0,
                           alignment: .leading)
                    .clipped()
            }
            .font(.system(size: subtitleSize))
            .foregroundStyle(cover > 0.5 ? Color.white.opacity(0.85) : Color.secondary)
            .animation(.easeInOut(duration: 0.2), value: cover > 0.5)
            .background(GeometryReader { geo in
                Color.clear.onAppear { subtitleWidth = geo.size.width }
                    .onChange(of: geo.size.width) { subtitleWidth = $0 }
            })
            .fixedSize()
            .scaleEffect(1 - shrink * 0.19)
            .opacity(1 - shrink)
            .position(x: shrink > 0 ? width / 2 : subtitleX, y: subtitleY)
            .allowsHitTesting(false)
            .accessibilityHidden(shrink > 0.9)

            // Settings: Ø38 visual (44pt tap target), centre level with
            // the locked name, clear of the trailing safe area.
            Button(action: onSettings) {
                ZStack {
                    Color.clear.frame(width: 44, height: 44)
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 38, height: 38)
                        .compatGlass(interactive: true, in: Circle())
                }
                .contentShape(Circle())
            }
            .foregroundStyle(expanded && morph < 0.5 ? Color.white : Theme.accent)
            .animation(.easeInOut(duration: 0.2), value: expanded && morph < 0.5)
            .accessibilityLabel(String(localized: "设置"))
            .position(x: width - trailing - 16 - 22, y: barCentre)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    @ViewBuilder
    private func nameText(_ displayName: String?, color: Color) -> some View {
        Group {
            if let displayName {
                Text(displayName)
            } else {
                Text(String(localized: "登录 Yowave"))
            }
        }
        .font(.system(size: nameSize, weight: .semibold))
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .background(GeometryReader { geo in
            Color.clear.onAppear { nameWidth = geo.size.width }
                .onChange(of: geo.size.width) { nameWidth = $0 }
        })
    }

    /// One row of round shortcut buttons with labels. Diameter stays at
    /// least 44 even with six entries; the row height is fixed so a login
    /// change does not shove the playlists up or down.
    private func shortcutRow(width: CGFloat) -> some View {
        let items = rows.flatMap { $0 }
        let count = max(items.count, 1)
        let diameter = min(52, max(44, (width - 72 - 17 * CGFloat(count - 1)) / CGFloat(count)))
        let spacing = max(6, (width - 72 - diameter * CGFloat(count)) / CGFloat(max(count - 1, 1)))
        return HStack(alignment: .top, spacing: spacing) {
            ForEach(items) { item in
                Button(action: item.action) {
                    VStack(spacing: 6) {
                        Image(systemName: item.icon)
                            .font(.system(size: 21 * diameter / 52, weight: .regular))
                            .foregroundStyle(item.disabled ? Color.secondary : item.color)
                            .frame(width: diameter, height: diameter)
                            .compatGlass(in: Circle())
                        Text(item.title)
                            .font(.system(size: shortcutLabelSize))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(width: min(58, diameter + 6))
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .disabled(item.disabled)
                .opacity(item.disabled ? 0.45 : 1)
                .accessibilityLabel(item.title)
                .accessibilityHint(item.disabledReason ?? "")
            }
        }
        .frame(height: 86, alignment: .top)
        .padding(.horizontal, 20)
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84),
                   value: items.map(\.id))
    }
}

struct TelegramRow: Identifiable {
    let title: String
    let icon: String
    let color: Color
    var disabled = false
    var disabledReason: String? = nil
    let action: () -> Void
    var id: String { icon }
}

/// Never rest half-collapsed: settle on the avatar or on the locked bar.
/// The midpoint threshold keeps the snap jump as small as it can be.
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
            if lockToAvatar {
                if y > 0 { target.rect.origin.y = 0 }
            } else if enabled, y > 0, y < 132 {
                target.rect.origin.y = y < 66 ? 0 : 132
            }
        }
    }
}

/// Scroll phase on iOS 18+, drag tracking before that: tells a real pull
/// from a bounce, and when the page has truly come to rest.
private struct TelegramScrollPhase: ViewModifier {
    @Binding var isInteracting: Bool
    @Binding var isIdle: Bool
    @State private var idleTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18, *) {
                content.onScrollPhaseChange { _, phase in
                    switch phase {
                    case .interacting:
                        idleTask?.cancel()
                        isInteracting = true
                        isIdle = false
                    case .tracking, .decelerating, .animating:
                        isInteracting = false
                        isIdle = false
                    case .idle:
                        isInteracting = false
                        isIdle = true
                    @unknown default:
                        break
                    }
                }
            } else {
                content.simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { _ in
                            idleTask?.cancel()
                            isInteracting = true
                            isIdle = false
                        }
                        .onEnded { _ in
                            isInteracting = false
                            idleTask?.cancel()
                            idleTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(350))
                                guard !Task.isCancelled else { return }
                                isIdle = true
                            }
                        }
                )
            }
        }
        .onDisappear { idleTask?.cancel() }
    }
}

private struct TelegramScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}
#endif
