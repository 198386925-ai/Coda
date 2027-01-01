#if os(iOS)
import SwiftUI
import UIKit

/// Telegram-iOS profile screen: pinned collapsing header (island suck-in),
/// pull down for the full-width cover, grouped rows below.
struct TelegramProfilePage<Footer: View>: View {
    let entries: [LibraryAccountEntry]
    let rows: [[TelegramRow]]
    let onSettings: () -> Void
    let onLogin: () -> Void
    @ViewBuilder let footer: () -> Footer

    @State private var scroll: CGFloat = 0
    @State private var expanded = false

    private var url: URL? { entries.first?.avatarURL.flatMap(URL.init(string:)) }

    private func clamp(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

    var body: some View {
        GeometryReader { outer in
            let inset = outer.safeAreaInsets.top
            let width = outer.size.width
            let rest = expanded ? width : inset + 200

            ScrollView {
                VStack(spacing: 0) {
                    header(inset: inset, width: width, rest: rest)
                        .frame(width: width, height: rest, alignment: .top)
                        // Pinned to the top of the screen.
                        .offset(y: scroll)
                        .zIndex(1)
                    VStack(spacing: 24) {
                        ForEach(rows.indices, id: \.self) { card(rows[$0]) }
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
            .onPreferenceChange(TelegramScrollKey.self) { value in
                scroll = value
                if value < -40, !expanded, url != nil {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    setExpanded(true)
                } else if value > 30, expanded {
                    setExpanded(false)
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }

    private func setExpanded(_ value: Bool) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.86)) { expanded = value }
    }

    private func header(inset: CGFloat, width: CGFloat, rest: CGFloat) -> some View {
        let up = max(scroll, 0)
        let pull = max(-scroll, 0)
        let bar = inset + 44
        let height = expanded ? max(bar, width - scroll) : max(bar, inset + 200 - up + pull)
        let shrink = clamp((up - 80) / 46)
        let nameY = expanded ? height - 46 : max(inset + 16, inset + 148 - up + pull * 0.6)
        let subtitleY = expanded ? height - 21 : max(inset + 36, inset + 175 - up + pull * 0.6)
        let align: Alignment = expanded ? .leading : .center
        let island = TelegramIslandAvatar.islandInset
        let sucking = !expanded && up > 3 && island != nil
        let size: CGFloat = 100 * (1 + min(pull, 90) / 450)
        let fade = island == nil ? 1 - clamp(up / 60) : 1

        return ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
                .frame(height: height)

            if sucking, let island {
                TelegramIslandAvatar(url: url, inset: island, offset: up, pull: 0,
                                     hostTop: 0, width: width) {}
            } else {
                CachedAsyncImage(url: url) {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable().scaledToFill().foregroundStyle(.secondary)
                }
                .frame(width: expanded ? width : size, height: expanded ? height : size)
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.35), .clear, .clear, .black.opacity(0.6)],
                                   startPoint: .top, endPoint: .bottom)
                        .opacity(expanded ? 1 : 0)
                }
                .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : size / 2, style: .circular))
                .contentShape(Rectangle())
                .onTapGesture { if url != nil { setExpanded(!expanded) } }
                .position(x: width / 2,
                          y: expanded ? height / 2 : inset + 72 - up + pull * 0.6)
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
            .foregroundStyle(expanded ? Color.white : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(width: width - (shrink > 0 && !expanded ? 150 : 32), alignment: align)
            .scaleEffect(expanded ? 1 : 1 - shrink * (1 - 17 / 28))
            .position(x: width / 2, y: nameY)

            HStack(spacing: 6) {
                ForEach(entries) { PlatformMark(provider: $0.provider, size: 15) }
                Text(entries.isEmpty ? "Yowave" : entries.map(\.provider.name).joined(separator: " · "))
                    .lineLimit(1)
            }
            .font(.system(size: 16))
            .foregroundStyle(expanded ? Color.white.opacity(0.8) : Color.secondary)
            .frame(width: width - 32, alignment: align)
            .scaleEffect(expanded ? 1 : 1 - shrink * 0.19)
            .position(x: width / 2, y: subtitleY)

            HStack {
                Spacer()
                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("设置")
            }
            .padding(.horizontal, 16)
            .padding(.top, inset)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private func card(_ items: [TelegramRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                Button(action: item.action) {
                    HStack(spacing: 14) {
                        Image(systemName: item.icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(item.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text(item.title).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(item.disabled)
                .opacity(item.disabled ? 0.4 : 1)
                if item.id != items.last?.id { Divider().padding(.leading, 60) }
            }
        }
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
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
