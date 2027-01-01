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
                .onAppear { safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top) }
                .onChange(of: geo.safeAreaInsets.top) { _ in
                    safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top)
                }
                .onChange(of: geo.size) { _ in
                    safeTop = max(geo.frame(in: .global).minY, geo.safeAreaInsets.top)
                }
        })
        .textCase(nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        // Always transparent on phone: the overlay name locks into this
        // bar, and a material backdrop would bury it.
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(isPhone && headerCollapse < 0.9 ? .dark : nil, for: .navigationBar)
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
                        let t = min(max((headerCollapse - 0.85) / 0.12, 0), 1)
                        Image(systemName: "gearshape")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color(red: 1 - t, green: 1 - t, blue: 1 - t))
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(Color.white.opacity(0.28 - 0.18 * t)))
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

    // MARK: - Phone identity overlay (Telegram island mask)

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One copy of avatar/name/platform, drawn as an overlay on the
    /// header block inside the scroll content. Telegram profile spec:
    /// circular cover radius 51, 540-frame UserAvatarMask vector mask
    /// (Line op 544, Avatar op 153, past op stops rendering), disc
    /// shrinks only to 0.55x with blur max 10 + black fade + vignette,
    /// frame = clamp(scrollY/120)*540, name travels 131 and shrinks
    /// to 0.6x locking in the bar, subtitle 0.8x fading out. No
    /// pull-down expansion state. Island frame is estimated; iOS has
    /// no public API for it.
    private var identityOverlay: some View {
        GeometryReader { geo in
            let entries = LibraryAccountEntry.enabled
            let headerTop = geo.frame(in: .global).minY
            let safeTop = safeTop ?? (headerTop - 12)
            let restTop = safeTop + 12
            let measuredOffset = restTop - headerTop
            let landscape = geo.size.width > 700
            // Telegram profile spec (540-frame UserAvatarMask): no
            // pull-down expansion state; scrollY clamps at 0.
            let scrollY = landscape ? 0 : min(max(measuredOffset, 0), 158)
            let collapse = scrollY / 158
            let frame = min(scrollY / 120, 1) * 540
            let cover = frame / 540
            let row = safeTop - 22
            let localY: (CGFloat) -> CGFloat = { $0 - headerTop }
            // AVATAR_RADIUS 51, MASK_SCALE 51/150, ISLAND_MASK_TOP 47.5,
            // MASK_AVATAR_CENTER_Y 234: rest centre 47.5 + 234*0.34.
            let restY: CGFloat = 47.5 + 234 * 0.34
            let discY = restY - scrollY + 17 * collapse
            let discScale = 1 - (1 - 0.55) * collapse
            let photoBlur = 10 * min(max(-0.1 + 1.1 * cover, 0), 1)
            let fade = min(max(-0.25 + 1.55 * cover, 0), 1)
            // NAME_TRAVEL 131, name shrinks to 0.6x and locks in the bar;
            // subtitle/platform shrinks to 0.8x and fades out.
            let nameRestY = row + 108
            let nameY = nameRestY - 131 * collapse
            let nameScale = 1 - 0.4 * collapse
            let platformScale = 1 - 0.2 * collapse
            let nameWidth = max(160, geo.size.width - 32 - collapse * 108)
            let centerX = geo.size.width / 2
            let maskTransform: (CGPoint) -> CGPoint = { point in
                CGPoint(x: centerX + (point.x - 170) * 0.34,
                        y: localY(47.5 + 13.6 + (point.y - 20) * 0.34))
            }

            // Telegram blue cover colour (from the avatar): radial
            // gradient compressing with the visible header height,
            // fading out at progress >= 0.97 as name/status turn black.
            let blueHeight = max(row + 188 - scrollY, row + 34)
            let blueOpacity = 1 - smoothstep(0.97, 1, collapse)
            let inkT = smoothstep(0.85, 0.97, collapse)
            let ink = Color(red: 1 - inkT, green: 1 - inkT, blue: 1 - inkT)
            ZStack {
                // Solid top block (page background) under the blue:
                // scrolled content is clipped behind the header/nav
                // area instead of sliding behind avatar and name.
                Rectangle()
                    .fill(Theme.LikedMusic.background(colorScheme))
                    .frame(width: geo.size.width + phoneLayout.contentInset * 2,
                           height: blueHeight)
                    .position(x: centerX, y: localY(blueHeight / 2))
                    .allowsHitTesting(false)
                Rectangle()
                    .fill(RadialGradient(
                        colors: [Color(red: 0x3a / 255, green: 0x96 / 255, blue: 0xe6 / 255),
                                 Color(red: 0x1e / 255, green: 0x64 / 255, blue: 0xc8 / 255),
                                 Color(red: 0x0e / 255, green: 0x36 / 255, blue: 0x80 / 255)],
                        center: UnitPoint(x: 0.5, y: 0.45),
                        startRadius: 0, endRadius: max(geo.size.width, blueHeight) * 0.75))
                    .frame(width: geo.size.width + phoneLayout.contentInset * 2,
                           height: blueHeight)
                    .position(x: centerX, y: localY(blueHeight / 2))
                    .opacity(blueOpacity)
                    .allowsHitTesting(false)

                // 540-frame vector mask, not metaball blur: Line
                // (op 544) droplet under the island, Avatar (op 153)
                // circle deforming into a droplet. Past op a layer
                // stops rendering, so nothing hangs at the end.
                if let path = TelegramIslandMask.path(TelegramIslandMask.line,
                                                      frame: Double(frame),
                                                      transform: maskTransform) {
                    path.fill(Color.black).allowsHitTesting(false)
                }
                if let path = TelegramIslandMask.path(TelegramIslandMask.avatar,
                                                      frame: Double(frame),
                                                      transform: maskTransform) {
                    path.fill(Color.black).allowsHitTesting(false)
                }

                // Circular cover: radius 51, only shrinks to 0.55x,
                // swallowed by mask clipping + blur (max 10) + black
                // fade + vignette, never to zero.
                ZStack {
                    Group {
                        if let entry = entries.first {
                            CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable().scaledToFill().foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().scaledToFill().foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                    .scaleEffect(1.25)
                    .blur(radius: photoBlur)
                    Color.black.opacity(fade)
                    RadialGradient(colors: [.clear, .black.opacity(0.8 * cover)],
                                   center: .center, startRadius: 23, endRadius: 51)
                }
                .frame(width: 102, height: 102)
                .clipShape(Circle())
                .scaleEffect(discScale)
                .position(x: centerX, y: localY(discY))
                .onTapGesture { if scrollY < 10 { showSettings = true } }
                .allowsHitTesting(scrollY < 10)

                // Name above the avatar mask.
                VStack(spacing: 3) {
                    if let entry = entries.first {
                        Text(entry.nickname)
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(width: nameWidth, height: 34)
                            .scaleEffect(nameScale)
                    } else {
                        Button { showLogin = true } label: {
                            Text("登录 Yowave")
                                .font(.system(size: 27, weight: .bold))
                                .foregroundStyle(ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(width: nameWidth, height: 34)
                                .scaleEffect(nameScale)
                        }
                        .buttonStyle(.plain)
                    }
                    Group {
                        if entries.isEmpty {
                            Text("Yowave")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.85))
                        } else {
                            HStack(spacing: 8) {
                                ForEach(entries) { entry in
                                    PlatformMark(provider: entry.provider, size: 16)
                                }
                            }
                            .foregroundStyle(Color.white.opacity(0.85))
                        }
                    }
                    .frame(width: nameWidth, height: 20)
                    .scaleEffect(platformScale)
                    .opacity(1 - collapse)
                }
                .position(x: centerX, y: localY(nameY + 28))
                .allowsHitTesting(entries.isEmpty && collapse < 0.5)
            }
            .onChange(of: collapse) { headerCollapse = $0 }
        }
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
