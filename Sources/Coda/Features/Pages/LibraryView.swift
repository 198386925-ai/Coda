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
    @State private var scrollOffset: CGFloat = 0
    @State private var headerRestY: CGFloat?
    @Environment(\.colorScheme) private var colorScheme

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        libraryPage
        .overlay {
            if isPhone { identityOverlay }
        }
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
                        // Reserved room for the overlay identity at rest:
                        // avatar 96 + name 28 + platform 17 and their gaps.
                        Color.clear.frame(height: 166)
                    }
                    accountHeader
                }
                .background(GeometryReader { geo in
                    Color.clear
                        .onChange(of: geo.frame(in: .global).minY) { y in
                            trackScroll(headerY: y)
                        }
                        .onAppear {
                            trackScroll(headerY: geo.frame(in: .global).minY)
                        }
                })
                    .padding(.horizontal, phoneLayout.contentInset)
                    .padding(.top, 12)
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

    private func trackScroll(headerY y: CGFloat) {
        if headerRestY == nil || y > (headerRestY ?? y) { headerRestY = y }
        scrollOffset = max(0, (headerRestY ?? y) - y)
    }

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// One copy of avatar/name/platform, drawn over the scroll content.
    /// Geometry follows the profile-collapse formulas the user approved:
    /// suction runs over the first 135pt of scroll, the avatar centre
    /// lerps to the island centre and its radius shrinks to zero, a black
    /// neck joins it to the island from suction 0.30, and the name locks
    /// into the top bar shrinking 28 -> 17 over its last 36pt of travel.
    /// The island frame is estimated (125x37, 11pt from the top); iOS has
    /// no public API for it, so the neck may sit a few points off.
    private var identityOverlay: some View {
        GeometryReader { geo in
            let entries = LibraryAccountEntry.enabled
            let restY = headerRestY ?? 170
            let offset = scrollOffset
            let suction = min(offset / 135, 1)
            let islandCenter = CGPoint(x: geo.size.width / 2, y: 29.5)
            let avatarRest = CGPoint(x: geo.size.width / 2, y: restY + 48)
            let avatarCenter = CGPoint(
                x: avatarRest.x + (islandCenter.x - avatarRest.x) * suction,
                y: avatarRest.y + (islandCenter.y - avatarRest.y) * suction)
            let avatarRadius = 48 * pow(1 - suction, 0.85)
            let nameRestY = restY + 121
            let nameLockY: CGFloat = 79
            let nameY = max(nameLockY, nameRestY - offset)
            let nameTravel = max(nameRestY - nameLockY, 1)
            let shrink = smoothstep(nameTravel - 36, nameTravel, offset)
            let nameScale = 1 - shrink * (1 - CGFloat(17) / 28)
            let platformScale = 1 - shrink * (1 - CGFloat(11) / 17)
            let platformGap = 35 - shrink * (35 - 16.7)
            let pocket = smoothstep(135, 155, offset)

            ZStack {
                // Soft pocket: scrolled content fades under the locked name.
                LinearGradient(
                    colors: [Theme.LikedMusic.background(colorScheme),
                             Theme.LikedMusic.background(colorScheme).opacity(0)],
                    startPoint: .top, endPoint: .bottom)
                    .frame(height: 124)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .opacity(pocket)
                    .allowsHitTesting(false)

                if suction >= 0.30, avatarRadius > 0.5 {
                    neckPath(islandCenter: islandCenter,
                             avatarCenter: avatarCenter, radius: avatarRadius)
                        .fill(Color.black)
                        .opacity(min((suction - 0.30) / 0.1, 1)
                                 * (1 - smoothstep(0.96, 1, suction)))
                        .allowsHitTesting(false)
                }

                if avatarRadius > 0.5 {
                    ZStack {
                        if let entry = entries.first {
                            CachedAsyncImage(url: entry.avatarURL.flatMap(URL.init(string:))) {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable().foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: "person.crop.circle.fill")
                                .resizable().foregroundStyle(.secondary)
                        }
                        Circle().fill(Color.black)
                            .opacity(0.6 * smoothstep(0.35, 0.95, suction))
                    }
                    .frame(width: avatarRadius * 2, height: avatarRadius * 2)
                    .clipShape(Circle())
                    .opacity(1 - smoothstep(0.96, 1, suction))
                    .position(avatarCenter)
                    .allowsHitTesting(false)
                }

                VStack(spacing: platformGap - 27) {
                    if let entry = entries.first {
                        Text(entry.nickname)
                            .font(.system(size: 28, weight: .bold))
                            .lineLimit(1)
                            .scaleEffect(nameScale)
                            .frame(height: 34)
                    } else {
                        Button { showLogin = true } label: {
                            Text("登录 Coda")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(Theme.accent)
                                .lineLimit(1)
                                .scaleEffect(nameScale)
                                .frame(height: 34)
                        }
                        .buttonStyle(.plain)
                    }
                    Text(entries.isEmpty ? "Coda"
                         : entries.map(\.provider.name).joined(separator: " · "))
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .scaleEffect(platformScale)
                        .frame(height: 20)
                }
                .position(x: geo.size.width / 2,
                          y: nameY + (platformGap - 27 + 54) / 2 - 17)
                .allowsHitTesting(entries.isEmpty)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    /// Tangent neck between the island capsule and the shrinking avatar.
    private func neckPath(islandCenter: CGPoint, avatarCenter: CGPoint,
                          radius: CGFloat) -> Path {
        let islandHalfWidth: CGFloat = 62.5
        let islandBottom = islandCenter.y + 18.5
        var path = Path()
        path.move(to: CGPoint(x: islandCenter.x - islandHalfWidth, y: islandCenter.y))
        path.addQuadCurve(
            to: CGPoint(x: avatarCenter.x - radius, y: avatarCenter.y),
            control: CGPoint(x: islandCenter.x - islandHalfWidth, y: islandBottom + 24))
        path.addLine(to: CGPoint(x: avatarCenter.x + radius, y: avatarCenter.y))
        path.addQuadCurve(
            to: CGPoint(x: islandCenter.x + islandHalfWidth, y: islandCenter.y),
            control: CGPoint(x: islandCenter.x + islandHalfWidth, y: islandBottom + 24))
        path.closeSubpath()
        return path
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
