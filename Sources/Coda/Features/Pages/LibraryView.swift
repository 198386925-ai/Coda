import SwiftUI

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @State private var showSettings = false
    /// How far the phone header has scrolled up, in points. Drives the
    /// single overlay identity (avatar suction into the island, name lock).
    /// Global minY of the header block, as measured. The rest position is
    /// derived from the safe area in the overlay, never sampled, so a
    /// pull-down cannot pollute it.
    /// Global Y of the safe area top (navigation bar bottom), measured
    /// once from the page frame; it does not move while scrolling.
    @State private var safeTop: CGFloat? = nil
    /// Pull-down cover latch: once pulled past the threshold the cover
    /// stays expanded after release (Telegram), until scrolled up.
    @State private var coverLatched = false
    @State private var coverLatch: CGFloat = 0
    @State private var pullState: CGFloat = 0
    @State private var offsetState: CGFloat = 0
    /// Measured height of the page content without the scroll filler.
    @State private var baseContentHeight: CGFloat = 0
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
                        Image(systemName: "gearshape")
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
              VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                // The section spacing, then the account header's top padding.
                VStack(spacing: 16) {
                    if isPhone {
                        // Reserved room for the identity at rest (avatar
                        // centre row+50, name row+135, platform row+165).
                        // Extra room while the cover is latched open, so
                        // the name below the cover never sits on the
                        // shortcut row. The pull term keeps the shortcuts
                        // at their settled place while still holding.
                        Color.clear.frame(height: 138 + 250 * coverSpacerFactor)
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
              .background(GeometryReader { geo in
                  Color.clear
                      .onAppear { baseContentHeight = geo.size.height }
                      .onChange(of: geo.size.height) { h in
                          if abs(h - baseContentHeight) > 1 { baseContentHeight = h }
                      }
              })
              // However few playlists there are, the page must always
              // scroll far enough to hide the avatar into the island
              // and lock the name: pad short content up to a screen
              // plus 180pt. Tall content gets no filler.
              if isPhone, scrollFiller > 0 {
                  Color.clear.frame(height: scrollFiller)
              }
            }
        }
    }

    private var scrollFiller: CGFloat {
        #if os(iOS)
        guard baseContentHeight > 0 else { return 0 }
        return max(0, TelegramIslandAvatar.screenHeight + 180 - baseContentHeight)
        #else
        return 0
        #endif
    }

    private var coverSpacerFactor: CGFloat {
        let collapse = 1 - smoothstep(0, 120, offsetState)
        return max(0, coverLatch * collapse - pullState / 250)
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

    // MARK: - Phone identity overlay (island suction)

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Dynamic Island phones get Telegram's suck-in; others keep the fade.
    @ViewBuilder
    private func avatarLayer<Fallback: View>(entry: LibraryAccountEntry?, geo: GeometryProxy,
                                             headerTop: CGFloat, offset: CGFloat, pull: CGFloat,
                                             expand: CGFloat,
                                             @ViewBuilder fallback: () -> Fallback) -> some View {
        #if os(iOS)
        if geo.size.width <= 700, let inset = TelegramIslandAvatar.islandInset {
            let full = geo.size.width + phoneLayout.contentInset * 2
            TelegramIslandAvatar(url: entry?.avatarURL.flatMap(URL.init(string:)),
                                 inset: inset, offset: offset, pull: pull, expand: expand,
                                 hostTop: headerTop, width: full) {
                showSettings = true
            }
            // Top-aligned to the header, horizontally centred.
            .position(x: geo.size.width / 2, y: TelegramIslandAvatar.canvasHeight(inset: inset) / 2)
        } else {
            fallback()
        }
        #else
        fallback()
        #endif
    }

    /// One copy of avatar/name/platform, drawn as an overlay on the
    /// header block inside the scroll content, so its pose is computed
    /// from the header's own frame in the same layout pass that moves
    /// the content: no @State round trip, no lagging second copy.
    /// Geometry reimplemented from Regram's profile collapse (the
    /// formulas, not its code), at its own rest geometry: avatar
    /// diameter 120 centred at row+50, name row+135, platform row+165
    /// (row = navigation button-row centre, 22pt above the safe area
    /// top), suction over the first 135pt of scroll, avatar centre
    /// lerping to the island centre, radius `60 * (1 - suction)^0.85`,
    /// neck joining at suction 0.299, name locking at row-6.8 and
    /// platform at row+9.9, shrinking over the last 36pt of travel.
    /// Offset is the header frame's own displacement from rest, so at
    /// rest it is exactly 0 and the avatar is fully shown. The pocket
    /// fades in only once the content top reaches the collapsed head.
    /// The island frame is estimated (125x37, 11pt from the top); iOS
    /// has no public API for it.
    private var identityOverlay: some View {
        GeometryReader { geo in
            let entries = LibraryAccountEntry.enabled
            let headerTop = geo.frame(in: .global).minY
            // Until the safe area is measured, pose at rest: no jump
            // from an assumed value on the first frame.
            let safeTop = safeTop ?? (headerTop - 12)
            let restTop = safeTop + 12
            let measuredOffset = restTop - headerTop
            // No dead zone: the avatar moves from the first point,
            // like the original. Landscape has no island suction.
            let landscape = geo.size.width > 700
            let rawOffset = landscape ? 0 : measuredOffset
            let offset = max(0, rawOffset)
            // Pull-down: the whole identity group follows at 0.6,
            // lagging the content like the original, so the avatar
            // never presses into the name.
            let pull = min(rawOffset < 0 ? -rawOffset : 0, 220)
            let suction = min(offset / 135, 1)
            let row = safeTop - 22
            let localY: (CGFloat) -> CGFloat = { $0 - headerTop }
            // No island suction: the avatar rides up with the content
            // and fades out before it reaches the island. No black
            // neck, no half-sucked avatar hanging under the cutout.
            let avatarRest = CGPoint(x: geo.size.width / 2, y: localY(row + 50 + pull * 0.6))
            let avatarCenter = CGPoint(x: avatarRest.x, y: avatarRest.y - offset)
            let avatarRadius = 60 * (1 + min(pull, 90) / 450)
            let avatarAlpha = 1 - smoothstep(0, 50, offset)
            let nameRestY = row + 135
            let nameLockY = row - 8.35
            // Pull-down cover: expands with the pull, then stays
            // latched open after release; scrolling up collapses it
            // over 120pt into the island suction.
            let expandPull = smoothstep(0, 160, pull)
            let expandLatched = coverLatch * (1 - smoothstep(0, 120, offset))
            let expand = max(expandPull, expandLatched)
            let coverH = TelegramIslandAvatar.screenHeight * 0.46
            let baseNameY = max(nameLockY, nameRestY - offset) + pull * 0.6
            let expandedNameY = coverH + 26 - offset
            let nameY = baseNameY * (1 - expand) + expandedNameY * expand
            let collapse = nameRestY - nameLockY
            let shrink = smoothstep(collapse - 36, collapse, offset)
            let nameScale = 1 - shrink * (1 - CGFloat(17) / 28)
            let platformScale = 1 - shrink * (1 - CGFloat(11) / 17)
            let platformGap = 30 - shrink * (30 - 16.7)
            // Pocket fades in with the name shrink (from ~106pt) and is
            // fully opaque before the name locks (~142pt), so playlist
            // rows never cross the locked name/platform text.
            let pocket = smoothstep(106, 138, offset)
            // Name width: nearly full at rest, leaving the gear its
            // room only once locked; long names scale, never truncate.
            let nameWidth = max(160, geo.size.width - 32 - shrink * 108)

            ZStack {
                // Frosted pocket, not a flat colour band: material
                // masked to fade out at its bottom edge, covering the
                // whole top region so unclipped content cannot show
                // through around the island or behind the locked name.
                // Page-background gradient, not material: no visible
                // band against the page colour, soft bottom edge.
                Rectangle()
                    .fill(LinearGradient(
                        stops: [.init(color: Theme.LikedMusic.background(colorScheme), location: 0),
                                .init(color: Theme.LikedMusic.background(colorScheme), location: 0.88),
                                .init(color: Theme.LikedMusic.background(colorScheme).opacity(0), location: 1)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: geo.size.width + phoneLayout.contentInset * 2,
                           height: row + 34)
                    .position(x: geo.size.width / 2,
                              y: localY((row + 34) / 2))
                    .opacity(pocket)
                    .allowsHitTesting(false)

                avatarLayer(entry: entries.first, geo: geo, headerTop: headerTop,
                            offset: offset, pull: pull, expand: expand) {
                    if avatarRadius > 0.5 {
                        ZStack {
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
                        .frame(width: avatarRadius * 2, height: avatarRadius * 2)
                        .clipShape(Circle())
                        .position(avatarCenter)
                        .opacity(avatarAlpha)
                        .onTapGesture { if suction < 0.1 { showSettings = true } }
                        .allowsHitTesting(suction < 0.1)
                    }
                }

                VStack(spacing: platformGap - 27) {
                    if let entry = entries.first {
                        Text(entry.nickname)
                            .font(.system(size: 28, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(width: nameWidth, height: 34)
                            .scaleEffect(nameScale)
                    } else {
                        Button { showLogin = true } label: {
                            Text("登录 Yowave")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(Theme.accent)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(width: nameWidth, height: 34)
                                .scaleEffect(nameScale)
                        }
                        .buttonStyle(.plain)
                    }
                    // Logged-in platforms show as icons, not text.
                    Group {
                        if entries.isEmpty {
                            Text("Yowave")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                ForEach(entries) { entry in
                                    PlatformMark(provider: entry.provider, size: 16)
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: nameWidth, height: 20)
                    .scaleEffect(platformScale)
                }
                .position(x: geo.size.width / 2,
                          y: localY(nameY + (platformGap - 27 + 54) / 2 - 17))
                .allowsHitTesting(entries.isEmpty && shrink < 0.5)
            }
            .onChange(of: Int(pull.rounded())) { _ in
                pullState = pull
                if pull > 70, !coverLatched {
                    coverLatched = true
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                        coverLatch = 1
                    }
                }
            }
            .onChange(of: Int(offset.rounded())) { _ in
                offsetState = offset
                if offset > 130, coverLatched {
                    coverLatched = false
                    coverLatch = 0
                }
            }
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
