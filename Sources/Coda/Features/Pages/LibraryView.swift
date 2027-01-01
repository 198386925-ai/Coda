import SwiftUI

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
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
                accountHeader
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
            extras: profileExtras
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

    #if os(iOS)
    private var telegramPage: some View {
        let colors: [String: Color] = ["star": .orange, "chart.bar": .pink, "chart.pie": .purple]
        let main = [
            TelegramRow(title: String(localized: "云盘"), icon: "icloud.fill", color: .blue,
                        disabled: !aggregate.hasCloud) { openPhoneShortcut(.cloud) },
            TelegramRow(title: String(localized: "最近播放"), icon: "clock.fill", color: .red) {
                openPhoneShortcut(.recents, requiresLogin: false)
            },
            TelegramRow(title: String(localized: "已下载"), icon: "arrow.down", color: .green) {
                openPhoneShortcut(.downloaded, requiresLogin: false)
            }
        ]
        let extras = profileExtras.map {
            TelegramRow(title: $0.title, icon: $0.icon, color: colors[$0.icon] ?? .gray, action: $0.action)
        }
        let settings = [TelegramRow(title: String(localized: "设置"), icon: "gearshape.fill", color: .gray) {
            showSettings = true
        }]
        return TelegramProfilePage(entries: LibraryAccountEntry.enabled,
                                   rows: [main, extras, settings],
                                   onSettings: { showSettings = true },
                                   onLogin: { showLogin = true }) {
            if !aggregate.providers.isEmpty { AggregateLibrarySections() }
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
