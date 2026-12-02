import AppKit
import SwiftUI

// MARK: Surfaces and labels

/// Tracked uppercase micro-label: section names, metric captions.
struct MetricEyebrow: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.Typography.micro)
            .tracking(Theme.Typography.microTracking)
            .foregroundStyle(Theme.Palette.inkSecondary)
    }
}

/// A matte card on the canvas: the tile of every bento grid.
struct BentoCard<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.bento, style: .continuous).fill(Theme.Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.bento, style: .continuous).strokeBorder(Theme.Palette.hairline))
    }
}

/// Rows in one rounded group, hairlines between them, an optional title above.
struct SettingsGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let title { Text(title).font(Theme.Typography.title).foregroundStyle(Theme.Palette.inkSecondary) }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row
                        if row.id != rows.last?.id {
                            Rectangle().fill(Theme.Palette.hairline).frame(height: 1).padding(.horizontal, Theme.Spacing.l)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: Theme.Radius.bento, style: .continuous).fill(Theme.Palette.card))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.bento, style: .continuous).strokeBorder(Theme.Palette.hairline))
        }
    }
}

/// Title, optional explanation, and a control on the right.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.Typography.body.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.Typography.caption.weight(.regular))
                        .foregroundStyle(Theme.Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Spacing.m)
            trailing
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, 13)
        .frame(minHeight: 52)
    }
}

/// An empty list's placeholder.
struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(Theme.Palette.accent)
                .padding(.bottom, Theme.Spacing.xs)
            Text(title).font(Theme.Typography.cardTitle)
            Text(message)
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xxl)
    }
}

/// App icons by bundle id, looked up once.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let icon = cache[bundleID] { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
        cache[bundleID] = icon
        return icon
    }
}

// MARK: Buttons

/// Capsule buttons: `primary` is the one accent call to action, `secondary` sits quietly in rows,
/// `destructive` for irreversible things.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }

    var kind = Kind.secondary
    var large = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize()
            .font(large ? Theme.Typography.title : Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, large ? 20 : 14)
            .frame(height: large ? 34 : 28)
            .background(Capsule().fill(background))
            .overlay(Capsule().strokeBorder(kind == .primary ? Color.clear : Theme.Palette.hairline))
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.Motion.pop, value: configuration.isPressed)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary: Theme.Palette.ink
        case .destructive: Theme.Palette.live
        }
    }

    private var background: Color {
        kind == .primary ? Theme.Palette.accent : Theme.Palette.row
    }
}

/// A capsule button with an optional symbol.
struct PillButton: View {
    let title: String
    var symbol: String?
    var kind = PillButtonStyle.Kind.secondary
    var large = false
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, kind: PillButtonStyle.Kind = .secondary, large: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.large = large
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(PillButtonStyle(kind: kind, large: large))
    }
}

// MARK: Data display

/// One bar of a breakdown: icon, name, a proportional bar, and its share.
struct HorizontalBarRow: View {
    var icon: NSImage?
    let label: String
    /// 0...1 of the longest bar's track.
    let fraction: Double
    let share: String
    let detail: String

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.dashed").resizable() }
            }
            .aspectRatio(contentMode: .fit)
            .frame(width: 18, height: 18)
            .foregroundStyle(Theme.Palette.inkSecondary)
            Text(label)
                .font(Theme.Typography.body)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 112, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.Palette.row)
                    Capsule()
                        .fill(Theme.Palette.accent.opacity(0.35 + 0.65 * fraction))
                        .frame(width: max(8, geo.size.width * fraction))
                }
            }
            .frame(height: 8)
            Text(share)
                .font(Theme.Typography.metric)
                .frame(width: 36, alignment: .trailing)
            Text(detail)
                .font(Theme.Typography.metric)
                .foregroundStyle(Theme.Palette.inkSecondary)
                .frame(width: 70, alignment: .trailing)
        }
        .animation(Theme.Motion.enter, value: fraction)
    }
}

/// A semicircular gauge; `content` sits in its bowl.
struct ArcGauge<Content: View>: View {
    /// 0...1
    let fraction: Double
    var lineWidth: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { geo in
            // The circle is inset by half the stroke so the arc's crown stays inside the frame.
            let diameter = min(geo.size.width, geo.size.height * 2)
            ZStack {
                arc(to: 1).stroke(Theme.Palette.row, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                if fraction > 0 {  // nothing to show yet: just the track, no stray dot
                    arc(to: min(1, fraction))
                        .stroke(LinearGradient(colors: [Theme.Palette.accent, Theme.Palette.coral], startPoint: .leading, endPoint: .trailing),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .animation(Theme.Motion.enter, value: fraction)
                }
            }
            .frame(width: diameter, height: diameter)
            .frame(width: geo.size.width, height: diameter / 2 + lineWidth / 2, alignment: .top)
            .clipped()
            .overlay(alignment: .bottom) { content }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .aspectRatio(2, contentMode: .fit)
    }

    /// The top half of a circle, left to right, cut at `fraction`.
    private func arc(to fraction: Double) -> some Shape {
        Circle().inset(by: lineWidth / 2).trim(from: 0.5, to: 0.5 + 0.5 * fraction)
    }
}

/// Days as a 7-row grid (one column per week), shaded by activity; the current streak is outlined.
struct StreakHeatmap: View {
    /// Activity per day, keyed by start of day.
    let activity: [Date: Int]
    let streak: Set<Date>
    var weeks = 18
    var cell: CGFloat = 13
    var spacing: CGFloat = 4
    var calendar = Calendar.current
    var today = Date()

    var body: some View {
        let columns = weekColumns()
        let peak = max(1, activity.values.max() ?? 1)
        HStack(alignment: .top, spacing: spacing) {
            VStack(alignment: .trailing, spacing: spacing) {
                Color.clear.frame(height: 14)
                ForEach(0..<7, id: \.self) { row in
                    Text(row % 2 == 1 ? weekdaySymbol(row) : "")
                        .font(Theme.Typography.micro)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                        .frame(height: cell)
                }
            }
            .frame(width: 26)
            ForEach(columns.indices, id: \.self) { c in
                VStack(spacing: spacing) {
                    Text(monthLabel(columns, c))
                        .font(Theme.Typography.micro)
                        .foregroundStyle(Theme.Palette.inkSecondary)
                        .fixedSize()
                        .frame(width: cell, height: 14, alignment: .leading)
                    ForEach(0..<7, id: \.self) { row in
                        dayCell(columns[c][row], peak: peak)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dayCell(_ day: Date?, peak: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        if let day {
            let level = Self.level(activity[day] ?? 0, peak: peak)
            shape
                .fill(level == 0 ? AnyShapeStyle(Theme.Palette.row) : AnyShapeStyle(Theme.Palette.accent.opacity(Self.opacities[level])))
                .overlay(shape.strokeBorder(streak.contains(day) ? Theme.Palette.coral.opacity(0.9) : .clear, lineWidth: 1))
                .overlay(shape.strokeBorder(calendar.isDate(day, inSameDayAs: today) ? Theme.Palette.ink.opacity(0.6) : .clear, lineWidth: 1))
                .frame(width: cell, height: cell)
                .help("\(day.formatted(date: .abbreviated, time: .omitted)): \(activity[day] ?? 0) words")
        } else {
            Color.clear.frame(width: cell, height: cell)  // after today
        }
    }

    static let opacities: [Double] = [0, 0.3, 0.5, 0.75, 1]

    /// 0 for none, then four steps relative to the busiest day.
    static func level(_ value: Int, peak: Int) -> Int {
        guard value > 0 else { return 0 }
        return min(4, 1 + Int(Double(value) / Double(max(1, peak)) * 3.999))
    }

    /// `weeks` columns ending with the week holding today; days after today are nil.
    private func weekColumns() -> [[Date?]] {
        let todayStart = calendar.startOfDay(for: today)
        let weekday = calendar.component(.weekday, from: todayStart)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        guard let thisWeek = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return [] }
        return (0..<weeks).map { w in
            (0..<7).map { d -> Date? in
                guard let day = calendar.date(byAdding: .day, value: (w - weeks + 1) * 7 + d, to: thisWeek) else { return nil }
                return day > todayStart ? nil : day
            }
        }
    }

    private func weekdaySymbol(_ row: Int) -> String {
        let symbols = calendar.shortWeekdaySymbols
        return symbols[(calendar.firstWeekday - 1 + row) % 7]
    }

    /// The month's name above the first column that starts in it. The partial month at the left
    /// edge is named only when it has room before the next label.
    private func monthLabel(_ columns: [[Date?]], _ c: Int) -> String {
        func month(_ i: Int) -> Int? {
            guard columns.indices.contains(i), let first = columns[i].compactMap({ $0 }).first else { return nil }
            return calendar.component(.month, from: first)
        }
        guard let current = month(c), let first = columns[c].compactMap({ $0 }).first else { return "" }
        if c > 0 { return month(c - 1) == current ? "" : first.formatted(.dateTime.month(.abbreviated)) }
        return month(1) == current && month(2) == current ? first.formatted(.dateTime.month(.abbreviated)) : ""
    }
}

// MARK: Permissions

/// A permission, whether it's granted, and a button to grant it.
struct PermissionRow: View {
    let permission: Permission
    let isGranted: Bool

    var body: some View {
        SettingsRow(permission.title, subtitle: permission.purpose) {
            if isGranted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.Palette.success)
                    .transition(.scale.combined(with: .opacity))
            } else {
                PillButton("Allow", kind: .primary) { Task { await permission.request() } }
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Theme.Motion.pop, value: isGranted)
    }
}

/// Re-reads permissions every second while visible: macOS sends no change notifications for them.
struct PermissionPoller: ViewModifier {
    @Binding var granted: [Permission: Bool]

    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                granted = Dictionary(uniqueKeysWithValues: Permission.allCases.map { ($0, $0.isGranted) })
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

extension View {
    func pollingPermissions(_ granted: Binding<[Permission: Bool]>) -> some View {
        modifier(PermissionPoller(granted: granted))
    }
}

// MARK: Layout

/// Lays children out left to right, wrapping onto new lines (vocabulary chips).
struct FlowLayout: Layout {
    var spacing: CGFloat = Theme.Spacing.s

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.last.map { $0.y + $0.height } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var y: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                let last = rows[rows.count - 1]
                rows.append(Row(y: last.y + last.height + spacing))
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

// MARK: Windows and the Dock

/// Whether Yappy shows in the Dock and ⌘-Tab: always (a setting), or while one of its windows is open.
@MainActor
enum DockPolicy {
    static var alwaysVisible = false { didSet { update() } }
    static var openWindows = 0 { didSet { update() } }

    static func update() {
        NSApp?.setActivationPolicy(alwaysVisible || openWindows > 0 ? .regular : .accessory)
    }
}

/// Puts a window in front on the active Space and counts it for `DockPolicy`.
struct DockPresence: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(WindowReader { window in
                // Open on the Space the user is on (a full-screen app included), in front.
                window.collectionBehavior.insert(.moveToActiveSpace)
                window.makeKeyAndOrderFront(nil)
            })
            .onAppear {
                DockPolicy.openWindows += 1
                NSApp.activate()
            }
            .onDisappear { DockPolicy.openWindows = max(0, DockPolicy.openWindows - 1) }
    }
}

extension View {
    func dockPresence() -> some View { modifier(DockPresence()) }
}

/// Hands the hosting `NSWindow` to `configure` once the view is in one.
private struct WindowReader: NSViewRepresentable {
    let configure: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { configure(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Window identifiers for `openWindow`.
enum WindowID {
    static let main = "main"
    static let welcome = "welcome"
}

/// A small round icon button that lights up on hover, for row actions.
struct RowIconButton: View {
    let symbol: String
    let help: String
    var tint = Theme.Palette.inkSecondary
    var size: CGFloat = 26
    var isActive = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(hovering || isActive ? tint : Theme.Palette.inkSecondary)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering || isActive ? Theme.Palette.row : .clear))
                .overlay(Circle().strokeBorder(Theme.Palette.hairline))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
