import SwiftUI

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @State private var showSettings = false
    /// How far the phone header has scrolled up, in points. Drives the
    /// single overlay identity (Telegram 540-frame mask into the island, name lock).
    /// Global minY of the header block, as measured. The rest position is
    /// derived from the safe area in the overlay, never sampled, so a
    /// pull-down cannot pollute it.
    /// Global Y of the safe area top (navigation bar bottom), measured
    /// once from the page frame; it does not move while scrolling.
    @State private var safeTop: CGFloat? = nil
    @State private var headerCollapse: CGFloat = 0
    @State private var pageHeight: CGFloat = 852
    @Environment(\.colorScheme) private var colorScheme

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        libraryPage
        // The identity overlay lives in the scroll content and draws
        // above the viewport into the island; do not clip it there.
        .modifier(IdentityScrollClip(enabled: isPhone))
        .background(GeometryReader { geo in
            Color.clear
                // The page frame already starts at the safe area top and
                // the proxy still reports the full top inset, so adding
                // them double-counts one safe area (~103pt): at rest the
                // offset read ~103 and the avatar was already sucked
                // into the island. Take whichever is larger; both name
                // the same line in the same global coordinates as the
                // header frame, so the rest offset is exactly 0.
                .onAppear { safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top); pageHeight = geo.size.height + geo.frame(in: .global).minY }
                .onChange(of: geo.safeAreaInsets.top) { _ in
                    safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top)
                }
                .onChange(of: geo.size) { _ in
                    safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top)
                    pageHeight = geo.size.height + geo.frame(in: .global).minY
                }
        })
        .textCase(nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // Always transparent on phone: the overlay name locks into this
        // bar, and a material backdrop would bury it.
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(isPhone && headerCollapse > 0.5 ? .dark : nil, for: .navigationBar)
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            async let saved: Void = AggregateCollections.shared.refresh(force: force)
            await refresh(force: force)
            await saved
        }
        .toolbar {
            if isPhone {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showSettings = true
                    } label: {
                        let t = min(max(headerCollapse, 0), 1)
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: t, green: t, blue: t))
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.gray.opacity(0.18 + 0.10 * t)))
                    }
                    .accessibilityLabel("设置")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
                    .navigationDestination(for: Destination.self) { destination in
                        // Settings only links to its own pages; the rest goes through openDestination below.
                        if case .settings(let page) = destination { SettingsPageView(page: page) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                showSettings = false
                            }
                        }
                    }
            }
            .modifier(SettingsDestinationRouting { destination in
                showSettings = false
                openDestination(destination)
            })
        }
    }

    private func refresh(force: Bool) async {
        if account.provider.supports(.profileStatistics), account.authenticatedAccountID != nil {
            if isPhone { await account.refreshSublists(force: force) }
            return
        }
        await account.refreshLibrary(force: force)
        if account.provider.supports(.collectionArtists) { await account.refreshSublists(force: force) }
    }

    private var libraryPage: some View {
        let entries = LibraryAccountEntry.enabled
        return ProfileDetailPage(artworkBackdropURL: isPhone ? nil : entries.first?.avatarURL,
                                 usesArtworkBackdrop: !isPhone) {
            // Its own stack, so the title can lift it on phone/compact; same spacing as the page's.
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                // The section spacing, then the account header's top padding.
                VStack(spacing: 16) {
                    if isPhone {
                        // Reserved room for the identity at rest
                        // (avatar centre 127, name row+123).
                        Color.clear.frame(height: 138)
                    }
                    accountHeader
                }
                .overlay {
                    if isPhone { identityOverlay }
                }
                    .padding(.horizontal, phoneLayout.contentInset)
                    .padding(.top, 12)
                    // Identity (and its pocket) draw above the playlist
                    // sections below, so rows cannot cross the locked name.
                    .zIndex(10)
                if !aggregate.providers.isEmpty { AggregateLibrarySections() }
                PlayerClearanceSpacer()
            }
        }
    }

    private var accountHeader: some View {
        LibraryAccountHeader(
            entries: LibraryAccountEntry.enabled,
            hasCloud: aggregate.hasCloud,
            onLogin: { showLogin = true },
            onCloud: { openPhoneShortcut(.cloud) },
            onRecents: { openPhoneShortcut(.recents, requiresLogin: false) },
            onDownloads: { openPhoneShortcut(.downloaded, requiresLogin: false) },
            extras: profileExtras,
            showsIdentity: !isPhone
        )
    }

    private func openPhoneShortcut(_ destination: Destination, requiresLogin: Bool = true) {
        if requiresLogin && !account.hasAuthCookie {
            showLogin = true
        } else {
            openDestination(destination)
        }
    }

    private var profileExtras: [LibraryShortcut] {
        var extras: [LibraryShortcut] = []
        if !aggregate.providers.isEmpty {
            extras.append(LibraryShortcut(title: String(localized: "我的收藏"), icon: "star") {
                openPhoneShortcut(.collections, requiresLogin: false)
            })
        }
        if account.provider.supports(.playRanking), isPhone {
            extras.append(LibraryShortcut(title: String(localized: "播放排行"), icon: "chart.bar") {
                openPhoneShortcut(.playRanking)
            })
        }
        extras.append(LibraryShortcut(title: String(localized: "听歌报告"), icon: "chart.pie") {
            openPhoneShortcut(.listeningReport, requiresLogin: false)
        })
        return extras
    }

    // MARK: - Phone identity (Telegram profile header, rewritten)

    private var identityOverlay: some View {
        GeometryReader { geo in
            TelegramProfileHeader(
                entries: LibraryAccountEntry.enabled,
                headerTop: geo.frame(in: .global).minY,
                safeTop: safeTop ?? (geo.frame(in: .global).minY - 12),
                width: geo.size.width,
                height: geo.size.height,
                contentInset: phoneLayout.contentInset,
                background: colorScheme == .dark ? Theme.LikedMusic.background(colorScheme) : Color(red: 0.937, green: 0.937, blue: 0.957),
                pageHeight: pageHeight,
                onAvatarTap: { showSettings = true },
                onLoginTap: { showLogin = true },
                onProgress: { headerCollapse = $0 })
        }
    }

}

/// Telegram iOS profile header, rewritten from the single-file HTML spec
/// (telegram-island-avatar.html). One scrollY drives everything:
/// p = clamp(scrollY/120), frame = round(p*540),
/// collapse = clamp(scrollY/131), progress = clamp(scrollY/158).
/// Circular cover radius 51 shrinks only to 0.55x and is swallowed by
/// the 540-frame UserAvatarMask clip + blur (max 10) + black fade +
/// vignette. Static state is grey background, black text, no blue.
/// Pulling down expands the circle into a full-screen image with
/// white name over it. Island position is estimated; iOS
/// has no public API for it.
private struct TelegramProfileHeader: View {
    let entries: [LibraryAccountEntry]
    let headerTop: CGFloat
    let safeTop: CGFloat
    let width: CGFloat
    let height: CGFloat
    let contentInset: CGFloat
    let background: Color
    let pageHeight: CGFloat
    let onAvatarTap: () -> Void
    let onLoginTap: () -> Void
    let onProgress: (CGFloat) -> Void

    private func clamp01(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    var body: some View {
        // Rest header top is safeTop + 12 by construction; never sampled.
        let measured = (safeTop + 12) - headerTop
        let scrollY = width > 700 ? 0 : min(max(measured, 0), 158)
        // Pull down: expand the circular avatar into a full-screen image.
        let expand = width > 700 ? 0 : clamp01(-measured / 240)
        let frame = (clamp01(scrollY / 120) * 540).rounded()
        let collapse = clamp01(scrollY / 131)
        let progress = clamp01(scrollY / 158)
        let restY: CGFloat = 47.5 + 234 * 0.34          // 127.06
        let discY = restY - scrollY + 17 * collapse
        let discScale = 1 + (0.55 - 1) * collapse
        let photoBlur = 10 * clamp01(-0.1 + 1.1 * frame / 540)
        let fade = clamp01(-0.25 + 1.55 * frame / 540)
        let cover = frame / 540
        let expandedHeight: CGFloat = 44 + 210          // 254
        let visibleHeight = expandedHeight - min(scrollY, 158)
        let nameOffset = -min(scrollY, 131) + 7 * collapse
        let nameScale = 1 - 0.4 * collapse
        let subtitleScale = 1 - 0.2 * collapse
        // Static: black text on grey. Expanded over the photo: white.
        let ink = Color(red: expand, green: expand, blue: expand)
        let centerX = width / 2
        let fullWidth = width + contentInset * 2
        let localY: (CGFloat) -> CGFloat = { $0 - headerTop }
        // Mask comp -> screen: x = centre + (cx - 170) * 0.34,
        // y = 47.5 + (cy - 20) * 0.34. No extra offset.
        let maskTransform: (CGPoint) -> CGPoint = { point in
            CGPoint(x: centerX + (point.x - 170) * 0.34,
                    y: localY(47.5 + (point.y - 20) * 0.34))
        }
        let linePath = TelegramIslandMask.path(TelegramIslandMask.line,
                                               frame: Double(frame),
                                               transform: maskTransform)
        let avatarPath = TelegramIslandMask.path(TelegramIslandMask.avatar,
                                                 frame: Double(frame),
                                                 transform: maskTransform)

        ZStack {
            // Layer 1/2: solid header block (content clipped behind it)
            // + fixed blue gradient, scaleY-compressed from the top.
            Rectangle()
                .fill(background)
                .frame(width: fullWidth, height: max(visibleHeight, pageHeight * expand))
                .position(x: centerX, y: localY(max(visibleHeight, pageHeight * expand) / 2))
                .allowsHitTesting(false)
            // Layer 3: mask composite. Black cover -> photo (clip r51,
            // blur) -> black fade -> vignette, all clipped into the
            // Avatar + Line mask paths. Past op a layer stops rendering.
            ZStack {
                Color.black.opacity(cover)
                ZStack {
                    Group {
                        if let entry = entries.first {
                            CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable().scaledToFill()
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().scaledToFill()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 122, height: 122)
                    .blur(radius: photoBlur)
                    Color.black.opacity(fade)
                        .frame(width: 122, height: 122)
                    RadialGradient(colors: [.clear, .black.opacity(0.8 * cover)],
                                   center: .center, startRadius: 44, endRadius: 51)
                        .frame(width: 102, height: 102)
                }
                .frame(width: 102, height: 102)
                .clipShape(Circle())
                .scaleEffect(discScale)
                .position(x: centerX, y: localY(discY))
            }
            .frame(width: width, height: height)
            .position(x: centerX, y: height / 2)
            .mask {
                ZStack {
                    if let linePath { linePath.fill(Color.white) }
                    if let avatarPath { avatarPath.fill(Color.white) }
                }
            }
            .opacity(expand > 0 ? 0 : 1)
            .allowsHitTesting(false)

            // Pull-down expansion: same photo morphs from the Ø102
            // circle to a full-screen image (corner 51 -> 0).
            if expand > 0 {
                let imgW = 102 + (fullWidth - 102) * expand
                let imgH = 102 + (pageHeight - 102) * expand
                let imgY = restY + (pageHeight / 2 - restY) * expand
                Group {
                    if let entry = entries.first {
                        CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().scaledToFill().foregroundStyle(.secondary)
                        }
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .resizable().scaledToFill().foregroundStyle(.secondary)
                    }
                }
                .frame(width: imgW, height: imgH)
                .clipShape(RoundedRectangle(cornerRadius: 51 * (1 - expand)))
                .position(x: centerX, y: localY(imgY))
                .allowsHitTesting(false)
            }

            // Avatar tap target at rest (disc itself is masked).
            Color.clear
                .frame(width: 102, height: 102)
                .contentShape(Circle())
                .position(x: centerX, y: localY(discY))
                .onTapGesture { if scrollY < 10 { onAvatarTap() } }
                .allowsHitTesting(scrollY < 10)

            // Layer 4: name + subtitle, above the mask.
            Group {
                if let entry = entries.first {
                    Text(entry.nickname)
                        .font(.system(size: 27, weight: .bold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                } else {
                    Button(action: onLoginTap) {
                        Text("登录 Yowave")
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: max(160, width - 32), height: 28)
            .scaleEffect(nameScale)
            .position(x: centerX, y: localY((190 + nameOffset) + (pageHeight - 96 - 190) * expand))
            .allowsHitTesting(entries.isEmpty && collapse < 0.5)

            Group {
                if entries.isEmpty {
                    Text("Yowave")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ink)
                } else {
                    HStack(spacing: 8) {
                        ForEach(entries) { entry in
                            PlatformMark(provider: entry.provider, size: 16)
                        }
                    }
                    .foregroundStyle(ink)
                }
            }
            .frame(width: max(160, width - 32), height: 18)
            .scaleEffect(subtitleScale)
            .opacity(0.85 * max(1 - collapse, expand))
            .position(x: centerX, y: localY((218 + nameOffset + collapse) + (pageHeight - 64 - 218) * expand))
            .allowsHitTesting(false)
        }
        .onChange(of: expand) { onProgress($0) }
    }
}

private struct IdentityScrollClip: ViewModifier {
    let enabled: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled, #available(iOS 17.0, macOS 14.0, *) {
            content.scrollClipDisabled()
        } else {
            content
        }
    }
}

/// Hands the settings sheet a navigation action that stays equal across body
/// passes. The router is held here, not as `LibraryView`'s own `@State`:
/// `LibraryView` is a tab root rebuilt on every window body pass, and a fresh
/// reference-typed initial value made each copy differ from the last. The
/// iOS 26 TabView then reconfigured itself on every pass, swapping in a new,
/// still empty mini player accessory, so opening the player found no zoom
/// source and grew it out of the middle of the screen.
private struct SettingsDestinationRouting: ViewModifier {
    let handler: (Destination) -> Void
    @State private var router = DestinationRouter()

    func body(content: Content) -> some View {
        content.environment(\.openDestination, router.action(handler))
    }
}
