import SwiftUI

/// The Yappy window: a slim icon rail beside an inset canvas, with Settings as a floating modal.
struct MainWindow: View {
    @Environment(Navigation.self) private var navigation

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Color.clear.frame(height: Theme.Size.titleStrip)  // traffic lights; drags the window
                HStack(spacing: 0) {
                    Rail()
                    page
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.Palette.canvas)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.Palette.hairline))
                        .padding([.trailing, .bottom], 8)
                }
            }
            .background(Theme.Palette.rail)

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

/// Logo on top, pages in the middle, Settings at the foot. ⌘1–4 switch pages, ⌘, opens Settings.
private struct Rail: View {
    @Environment(Navigation.self) private var navigation
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(spacing: 6) {
            Button { navigation.page = .home } label: { BrandMark(size: 24, isLive: state.phase == .listening) }
                .buttonStyle(.plain)
                .help("Yappy")
                .padding(.bottom, 18)
            ForEach(Array(MainPage.allCases.enumerated()), id: \.element) { index, page in
                RailButton(symbol: page.symbol, title: page.title, shortcut: KeyEquivalent(Character("\(index + 1)")),
                           isSelected: navigation.page == page && !navigation.isSettingsOpen) {
                    navigation.isSettingsOpen = false
                    navigation.page = page
                }
            }
            Spacer()
            RailButton(symbol: "gearshape", title: "Settings", shortcut: ",", isSelected: navigation.isSettingsOpen) {
                navigation.isSettingsOpen.toggle()
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 14)
        .frame(width: Theme.Size.rail)
    }
}

private struct RailButton: View {
    let symbol: String
    let title: String
    let shortcut: KeyEquivalent
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(isSelected ? Theme.Palette.ink : Theme.Palette.inkSecondary)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Theme.Palette.row : hovering ? Theme.Palette.wash : .clear))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(isSelected ? Theme.Palette.hairline : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: .command)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .animation(Theme.Motion.fade, value: isSelected)
    }
}

/// "● tier1_v1-coreml"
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
        case .failed(let why): why
        }
    }

    private var color: Color {
        switch model {
        case .loading: Theme.Palette.warning
        case .ready: Theme.Palette.success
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
