import SwiftUI

/// The full Yappy window: Home, Vocabulary, Commands and Settings.
struct MainWindow: View {
    @Environment(AppState.self) private var state
    @Environment(Navigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: Binding(get: { navigation.page }, set: { if let page = $0 { navigation.page = page } }))
                .navigationSplitViewColumnWidth(Theme.Size.sidebarWidth)
        } detail: {
            switch navigation.page {
            case .home: HomePage()
            case .vocabulary: VocabularyPage()
            case .commands: CommandsPage()
            case .settings: SettingsPage()
            }
        }
        .frame(minWidth: 780, minHeight: 540)
        .tint(Theme.Palette.ember)
        .dockPresence()
    }
}

private struct Sidebar: View {
    @Binding var selection: MainPage?
    @Environment(AppState.self) private var state

    var body: some View {
        List(selection: $selection) {
            ForEach(MainPage.allCases) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: Theme.Spacing.s) {
                BrandMark(size: 24)
                Text("Yappy").font(Theme.Typography.brand)
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.s)
        }
        .safeAreaInset(edge: .bottom) {
            ModelStatusLine(model: state.model)
                .padding(Theme.Spacing.m)
        }
    }
}

/// "● tier1_v1-coreml" in the sidebar footer.
struct ModelStatusLine: View {
    let model: AppState.ModelStatus

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(Theme.Typography.caption)
        .foregroundStyle(Theme.Palette.inkSecondary)
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.xs + 2)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(Theme.Palette.wash))
        .help(text)
    }

    private var text: String {
        switch model {
        case .loading(let what): what
        case .ready(let name, _): name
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

/// Title, subtitle and scrolling content, centred at a readable width.
struct PageScaffold<Content: View, Accessory: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() },
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                PageHeader(title: title, subtitle: subtitle) { accessory }
                content
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: Theme.Size.pageMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(title)
    }
}

struct PageHeader<Accessory: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(title).font(Theme.Typography.pageTitle)
                Text(subtitle)
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.l)
            accessory
        }
    }
}

/// A friendly placeholder for empty lists.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Theme.Palette.brand)
                .padding(.bottom, Theme.Spacing.xs)
            Text(title).font(Theme.Typography.heading)
            Text(message)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }
}
