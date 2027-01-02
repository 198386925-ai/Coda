import SwiftUI

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    /// Saved accounts feed the header's non-base faces; without observing
    /// the manager their avatar/nickname updates never redraw the page.
    @ObservedObject private var accounts = MusicAccountManager.shared
    @State private var showSettings = false

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        page
        .textCase(nil)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            async let saved: Void = AggregateCollections.shared.refresh(force: force)
            await refresh(force: force)
            await saved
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
        await ImageCache.shared.forgetFailures()
        if account.provider.supports(.profileStatistics), account.authenticatedAccountID != nil {
            if isPhone { await account.refreshSublists(force: force) }
            return
        }
        await account.refreshLibrary(force: force)
        if account.provider.supports(.collectionArtists) { await account.refreshSublists(force: force) }
    }

    private var libraryPage: some View {
        let entries = LibraryAccountEntry.enabled
        return ProfileDetailPage(artworkBackdropURL: entries.first?.avatarURL, usesArtworkBackdrop: true) {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                accountHeader(entries: entries)
                    .padding(.horizontal, phoneLayout.contentInset)
                    .padding(.top, 12)
                AggregateLibrarySections()
                PlayerClearanceSpacer()
            }
        }
    }

    private func accountHeader(entries: [LibraryAccountEntry]) -> some View {
        LibraryAccountHeader(
            entries: entries,
            hasCloud: aggregate.hasCloud,
            onLogin: { showLogin = true },
            onCloud: { openPhoneShortcut(.cloud) },
            onRecents: { openPhoneShortcut(.recents, requiresLogin: false) },
            onDownloads: { openPhoneShortcut(.downloaded, requiresLogin: false) },
            extras: profileExtras
        )
    }

    private func openPhoneShortcut(_ destination: Destination, requiresLogin: Bool = true) {
        if destination == .cloud {
            // Cloud belongs to whichever signed-in platform offers it, not
            // only the base account; say why when none does.
            if aggregate.hasCloud {
                openDestination(destination)
            } else if aggregate.providers.isEmpty {
                showLogin = true
            } else {
                ToastCenter.shared.show(String(localized: "当前平台不支持云盘"))
            }
            return
        }
        if requiresLogin && !account.hasAuthCookie && aggregate.providers.isEmpty {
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
        if isPhone {
            extras.append(LibraryShortcut(title: String(localized: "播放排行"), icon: "chart.bar") {
                if aggregate.providers.contains(where: { $0.supports(.playRanking) }) {
                    openPhoneShortcut(.playRanking)
                } else if aggregate.providers.isEmpty {
                    showLogin = true
                } else {
                    ToastCenter.shared.show(String(localized: "当前平台不支持播放排行"))
                }
            })
        }
        extras.append(LibraryShortcut(title: String(localized: "听歌报告"), icon: "chart.pie") {
            openPhoneShortcut(.listeningReport, requiresLogin: false)
        })
        return extras
    }

    #if os(iOS)
    private var telegramPage: some View {
        let colors: [String: Color] = ["star": .orange, "chart.bar": .pink, "chart.pie": .purple]
        let main = [
            TelegramRow(title: String(localized: "云盘"), icon: "icloud", color: .blue,
                        disabled: false,
                        disabledReason: aggregate.hasCloud ? nil : String(localized: "当前平台不支持云盘")) {
                openPhoneShortcut(.cloud)
            },
            TelegramRow(title: String(localized: "最近播放"), icon: "clock", color: .red) {
                openPhoneShortcut(.recents, requiresLogin: false)
            },
            TelegramRow(title: String(localized: "已下载"), icon: "arrow.down", color: .green) {
                openPhoneShortcut(.downloaded, requiresLogin: false)
            }
        ]
        let extras = profileExtras.map {
            TelegramRow(title: $0.title, icon: $0.icon, color: colors[$0.icon] ?? .gray, action: $0.action)
        }
        return TelegramProfilePage(entries: LibraryAccountEntry.enabled,
                                   guestPlatformNames: aggregate.guestProviders
                                       .filter { aggregate.isEnabled($0) }.map(\.name).sorted(),
                                   rows: [main, extras],
                                   onSettings: { showSettings = true },
                                   onLogin: { showLogin = true }) {
            // Local collections and guest platforms still show with no
            // signed-in account; the sections hide their own empty parts.
            AggregateLibrarySections(insetsHeaders: false)
        }
    }
    #endif

    @ViewBuilder
    private var page: some View {
        #if os(iOS)
        if isPhone { telegramPage } else { libraryPage }
        #else
        libraryPage
        #endif
    }

}

private struct SettingsDestinationRouting: ViewModifier {
    let handler: (Destination) -> Void
    @State private var router = DestinationRouter()

    func body(content: Content) -> some View {
        content.environment(\.openDestination, router.action(handler))
    }
}
