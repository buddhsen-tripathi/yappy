import SwiftUI

/// The Yappy window: a navigation rail beside an inset canvas, with Settings as a floating modal.
/// The rail collapses to icons or expands with labels (⌘\), and remembers which.
struct MainWindow: View {
    @Environment(Navigation.self) private var navigation
    @Environment(PreferencesStore.self) private var store

    var body: some View {
        let collapsed = store.prefs.sidebarCollapsed
        ZStack {
            VStack(spacing: 0) {
                // Traffic lights, the sidebar toggle beside them; the rest drags the window.
                HStack(spacing: 0) {
                    SidebarToggle(collapsed: collapsed) { store.prefs.sidebarCollapsed.toggle() }
                        .padding(.leading, Theme.Size.trafficLightsInset)
                    Spacer()
                }
                .frame(height: Theme.Size.titleStrip)
                HStack(spacing: 0) {
                    Rail(collapsed: collapsed)
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.Palette.canvas)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.Palette.hairline))
                        .padding([.trailing, .bottom], 8)
                }
            }
            .background(Theme.Palette.rail)
            .animation(Theme.Motion.enter, value: collapsed)

            if navigation.isSettingsOpen {
                Theme.Palette.scrim
                    .onTapGesture { navigation.isSettingsOpen = false }
                    .transition(.opacity)
                SettingsModal { navigation.isSettingsOpen = false }
                    .padding(Theme.Spacing.xxl)
                    .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 940, minHeight: 640)
        .animation(Theme.Motion.enter, value: navigation.isSettingsOpen)
        .tint(Theme.Palette.accent)
        .dockPresence()
    }

    @ViewBuilder private var page: some View {
        switch navigation.page {
        case .home: HomePage()
        case .insights: InsightsPage()
        case .vocabulary: VocabularyPage()
        case .commands: CommandsPage()
        }
    }
}

private struct SidebarToggle: View {
    let collapsed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(hovering ? Theme.Palette.ink : Theme.Palette.inkSecondary)
                .frame(width: 28, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.Palette.wash : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("\\", modifiers: .command)
        .onHover { hovering = $0 }
        .help(collapsed ? "Show sidebar labels (⌘\\)" : "Collapse sidebar (⌘\\)")
        .accessibilityLabel(collapsed ? "Expand sidebar" : "Collapse sidebar")
    }
}

/// Logo on top, pages in the middle, Settings at the foot. ⌘1–4 switch pages, ⌘, opens Settings.
private struct Rail: View {
    let collapsed: Bool
    @Environment(Navigation.self) private var navigation
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { navigation.page = .home } label: {
                HStack(spacing: 10) {
                    BrandMark(size: 24, isLive: state.phase == .listening)
                    if !collapsed {
                        Text("Yappy")
                            .font(.system(size: 19, weight: .regular, design: .serif))
                            .foregroundStyle(Theme.Palette.ink)
                            .fixedSize()
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .frame(width: collapsed ? 36 : nil, alignment: collapsed ? .center : .leading)
                .padding(.leading, collapsed ? 0 : 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Yappy")
            .padding(.bottom, 18)
            ForEach(Array(MainPage.allCases.enumerated()), id: \.element) { index, page in
                RailButton(symbol: page.symbol, title: page.title, collapsed: collapsed,
                           shortcut: KeyEquivalent(Character("\(index + 1)")),
                           isSelected: navigation.page == page && !navigation.isSettingsOpen) {
                    navigation.isSettingsOpen = false
                    navigation.page = page
                }
            }
            Spacer()
            RailButton(symbol: "gearshape", title: "Settings", collapsed: collapsed, shortcut: ",",
                       isSelected: navigation.isSettingsOpen) {
                navigation.isSettingsOpen.toggle()
            }
        }
        .padding(.horizontal, 9)
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(width: collapsed ? Theme.Size.rail : Theme.Size.railExpanded, alignment: .leading)
        .clipped()
    }
}

private struct RailButton: View {
    let symbol: String
    let title: String
    let collapsed: Bool
    let shortcut: KeyEquivalent
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 20)
                if !collapsed {
                    Text(title)
                        .font(Theme.Typography.body)
                        .fixedSize()
                        .transition(.opacity)
                    Spacer(minLength: 0)
                }
            }
            .foregroundStyle(isSelected ? Theme.Palette.ink : Theme.Palette.inkSecondary)
            .padding(.horizontal, 8)
            .frame(width: collapsed ? 36 : nil, height: 36)
            .frame(maxWidth: collapsed ? nil : .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Theme.Palette.row : hovering ? Theme.Palette.wash : .clear))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Theme.Palette.hairline : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: .command)
        .onHover { hovering = $0 }
        .help(collapsed ? title : "")
        .accessibilityLabel(title)
        .animation(Theme.Motion.fade, value: isSelected)
    }
}

/// "● yappy-0.1-beta-coreml"
struct ModelStatusLine: View {
    let model: AppState.ModelStatus

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(Theme.Palette.inkSecondary)
        .help(text)
    }

    private var text: String {
        switch model {
        case .loading(let what): what
        case .ready(let name, let seconds): "\(name) · ready in \(seconds.formatted(.number.precision(.fractionLength(1)))) s"
        case .missing: "Not downloaded yet"
        case .failed(let why): why
        }
    }

    private var color: Color {
        switch model {
        case .loading: Theme.Palette.warning
        case .ready: Theme.Palette.success
        case .missing: Theme.Palette.warning
        case .failed: Theme.Palette.live
        }
    }
}

/// Serif title, subtitle and scrolling content at a readable width.
struct PageScaffold<Content: View, Accessory: View>: View {
    let title: String
    let subtitle: String?
    var maxWidth: CGFloat
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, maxWidth: CGFloat = Theme.Size.pageMaxWidth,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.maxWidth = maxWidth
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(Theme.Typography.pageTitle)
                        if let subtitle {
                            Text(subtitle)
                                .font(Theme.Typography.body)
                                .foregroundStyle(Theme.Palette.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: Theme.Spacing.l)
                    accessory
                }
                content
            }
            .padding(.horizontal, 44)
            .padding(.top, 36)
            .padding(.bottom, 44)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}
