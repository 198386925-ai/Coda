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
                // The section spacing, then the account header's top padding.
                VStack(spacing: 16) {
                    if isPhone {
                        // Reserved room for the identity at rest (avatar
                        // centre row+50, name row+135, platform row+165).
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

    // MARK: - Phone identity overlay (island suction)

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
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
            let pull = min(rawOffset < 0 ? -rawOffset : 0, 120)
            let suction = min(offset / 135, 1)
            // No Dynamic Island (small safe area): no neck to a
            // nonexistent cutout; the avatar just shrinks away.
            let hasIsland = safeTop > 50
            let row = safeTop - 22
            // Local coordinates: origin at the header block's top-left.
            let localY: (CGFloat) -> CGFloat = { $0 - headerTop }
            let island = CGRect(x: geo.size.width / 2 - 62.5,
                                y: localY(11), width: 125, height: 37)
            let avatarRest = CGPoint(x: geo.size.width / 2, y: localY(row + 50 + pull * 0.6))
            let avatarCenter = CGPoint(
                x: avatarRest.x,
                y: avatarRest.y + (island.midY - avatarRest.y) * suction)
            let avatarRadius = 60 * pow(1 - suction, 0.85) * (1 + min(pull, 90) / 450)
            let nameRestY = row + 135
            let nameLockY = row - 6.8
            let nameY = max(nameLockY, nameRestY - offset) + pull * 0.6
            let collapse = nameRestY - nameLockY
            let shrink = smoothstep(collapse - 36, collapse, offset)
            let nameScale = 1 - shrink * (1 - CGFloat(17) / 28)
            let platformScale = 1 - shrink * (1 - CGFloat(11) / 17)
            let platformGap = 30 - shrink * (30 - 16.7)
            // Pocket fades in late, once the content top reaches the
            // collapsed head (~166pt), not over the shortcuts.
            let pocket = smoothstep(146, 166, offset)
            // Neck layer fades in over the first points of scroll so
            // it is fully black by the time the shapes join at 0.299.
            let neckAlpha = smoothstep(0.5, 8, offset)
                * (1 - smoothstep(0.96, 1, suction))
            // Soft bridge blur grows as the neck forms.
            let neckBlur = 4 + 20 * smoothstep(0.299, 0.85, suction)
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
                                .init(color: Theme.LikedMusic.background(colorScheme), location: 0.72),
                                .init(color: Theme.LikedMusic.background(colorScheme).opacity(0), location: 1)],
                        startPoint: .top, endPoint: .bottom))
                    .frame(width: geo.size.width + phoneLayout.contentInset * 2,
                           height: row + 26)
                    .position(x: geo.size.width / 2,
                              y: localY((row + 26) / 2))
                    .opacity(pocket)
                    .allowsHitTesting(false)

                if hasIsland, suction >= 0.299, avatarRadius > 0.5 {
                    // Soft bridge: a blurred copy under the hard shape
                    // feathers the neck into island and avatar, plus a
                    // soft shade under the island.
                    neckPath(island: island, avatarCenter: avatarCenter,
                             radius: avatarRadius, suction: suction)
                        .fill(Color.black, style: FillStyle(eoFill: true))
                        .blur(radius: neckBlur)
                        .opacity(neckAlpha * 0.55)
                        .allowsHitTesting(false)
                    Ellipse()
                        .fill(Color.black.opacity(0.18))
                        .frame(width: island.width + 36, height: 44)
                        .blur(radius: 14)
                        .position(x: island.midX, y: island.maxY + 8)
                        .opacity(neckAlpha)
                        .allowsHitTesting(false)
                    // Even-odd hole: black stops at the photo's edge.
                    neckPath(island: island, avatarCenter: avatarCenter,
                             radius: avatarRadius, suction: suction)
                        .fill(Color.black, style: FillStyle(eoFill: true))
                        .opacity(neckAlpha)
                        .allowsHitTesting(false)
                }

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
                        Circle().fill(Color.black)
                            .opacity(smoothstep(0.35, 0.95, suction))
                    }
                    .frame(width: avatarRadius * 2, height: avatarRadius * 2)
                    .clipShape(Circle())
                    .position(avatarCenter)
                    .onTapGesture { if suction < 0.1 { showSettings = true } }
                    .allowsHitTesting(suction < 0.1)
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
                    Text(entries.isEmpty ? "Yowave"
                         : entries.map(\.provider.name).joined(separator: " · "))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: nameWidth, height: 20)
                        .scaleEffect(platformScale)
                }
                .position(x: geo.size.width / 2,
                          y: localY(nameY + (platformGap - 27 + 54) / 2 - 17))
                .allowsHitTesting(entries.isEmpty && shrink < 0.5)
            }
        }
    }

    /// The neck between island and avatar, geometry reimplemented from
    /// Regram's suction shape: each side is one cubic from a foot on the
    /// island capsule's outline to a point on the avatar's edge at
    /// `avatarAngle` from its top, leaving and arriving along the two
    /// outlines so the sides are concave and hug the shrinking avatar.
    /// Foot spread, angle and handle lengths (in avatar radii) follow
    /// their fitted table, interpolated over suction; the shapes join at
    /// 0.299 and the neck wraps the whole avatar by 0.85.
    private func neckPath(island: CGRect, avatarCenter: CGPoint,
                          radius r: CGFloat, suction: CGFloat) -> Path {
        // (suction, islandSpread, avatarAngle, islandHandle, avatarHandle)
        let table: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.299, 0.699, 0.525, 0.925, 0.600),
            (0.304, 0.703, 0.551, 0.725, 0.575),
            (0.309, 0.707, 0.576, 0.650, 0.525),
            (0.319, 0.739, 0.623, 0.450, 0.600),
            (0.35, 0.977, 0.747, 0.350, 0.725),
            (0.4, 1.218, 0.892, 0.425, 0.700),
            (0.45, 1.357, 1.008, 0.450, 0.675),
            (0.5, 1.442, 1.134, 0.425, 0.650),
            (0.55, 1.511, 1.274, 0.400, 0.625),
            (0.6, 1.683, 1.434, 0.425, 0.675),
            (0.65, 1.844, 1.627, 0.500, 0.775),
            (0.7, 1.994, 1.877, 0.575, 0.950),
            (0.75, 2.076, 2.160, 0.825, 1.225),
            (0.8, 2.117, 2.478, 0.975, 1.100),
            (0.85, 2.173, 3.142, 1.200, 1.075),
            (1.0, 2.173, 3.142, 1.200, 1.075),
        ]
        let s = min(max(suction, table[0].0), 1)
        var neck = table[table.count - 1]
        for i in 1..<table.count where s <= table[i].0 {
            let lo = table[i - 1], hi = table[i]
            let t = (s - lo.0) / max(0.0001, hi.0 - lo.0)
            neck = (s,
                    lo.1 + (hi.1 - lo.1) * t,
                    lo.2 + (hi.2 - lo.2) * t,
                    lo.3 + (hi.3 - lo.3) * t,
                    lo.4 + (hi.4 - lo.4) * t)
            break
        }
        let corner = min(island.width, island.height) / 2
        let halfStraight = max(0, island.width / 2 - corner)
        let x0 = min(max(avatarCenter.x, island.midX - halfStraight),
                     island.midX + halfStraight)
        // A foot `distance` along the capsule outline from x0 toward `side`:
        // its point, the outline direction back toward the centre line, and
        // a point 2pt inside the capsule.
        func foot(_ distance: CGFloat, side: CGFloat)
            -> (point: CGPoint, inward: CGPoint, inside: CGPoint) {
            let straight = halfStraight - side * (x0 - island.midX)
            let phi = distance <= straight ? 0
                : min(CGFloat.pi / 2, (distance - straight) / max(0.0001, corner))
            let point = distance <= straight
                ? CGPoint(x: x0 + side * distance, y: island.maxY)
                : CGPoint(x: island.midX + side * (halfStraight + corner * sin(phi)),
                          y: island.midY + corner * cos(phi))
            let depth = min(2, corner * 0.5)
            return (point,
                    CGPoint(x: -side * cos(phi), y: sin(phi)),
                    CGPoint(x: point.x - side * depth * sin(phi),
                            y: point.y - depth * cos(phi)))
        }
        let left = foot(max(0, neck.1 * r), side: -1)
        let right = foot(max(0, neck.1 * r), side: 1)
        let sinA = sin(neck.2), cosA = cos(neck.2)
        // With the avatar inside the island the meeting points stay on the
        // line 1pt over its bottom and the handles shrink to nothing.
        let floorY = island.maxY - 1
        let meetY = avatarCenter.y - r * cosA
        let handleScale = min(max((meetY - floorY) / 2, 0), 1)
        let attachY = max(floorY, meetY)
        let p2 = CGPoint(x: avatarCenter.x - r * sinA, y: attachY)
        let p3 = CGPoint(x: avatarCenter.x + r * sinA, y: attachY)
        let islandHandle = neck.3 * r * handleScale
        let avatarHandle = neck.4 * r * handleScale

        var path = Path()
        path.addRoundedRect(in: island,
                            cornerSize: CGSize(width: corner, height: corner))
        path.move(to: left.point)
        path.addLine(to: left.inside)
        path.addLine(to: right.inside)
        path.addLine(to: right.point)
        path.addCurve(
            to: p3,
            control1: CGPoint(x: right.point.x + islandHandle * right.inward.x,
                              y: right.point.y + islandHandle * right.inward.y),
            control2: CGPoint(x: p3.x - avatarHandle * cosA,
                              y: p3.y - avatarHandle * sinA))
        path.addLine(to: p2)
        path.addCurve(
            to: left.point,
            control1: CGPoint(x: p2.x + avatarHandle * cosA,
                              y: p2.y - avatarHandle * sinA),
            control2: CGPoint(x: left.point.x + islandHandle * left.inward.x,
                              y: left.point.y + islandHandle * left.inward.y))
        path.closeSubpath()
        // Hole for the photo, filled even-odd by the caller.
        let hole = max(0, r - 0.5)
        path.addEllipse(in: CGRect(x: avatarCenter.x - hole,
                                   y: avatarCenter.y - hole,
                                   width: hole * 2, height: hole * 2))
        return path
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
