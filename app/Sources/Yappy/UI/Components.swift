import AppKit
import SwiftUI

/// Small-caps section title.
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.inkSecondary)
    }
}

/// A rounded, softly filled container: the basic surface of the window and menu.
struct Card<Content: View>: View {
    var padding: CGFloat = Theme.Spacing.l
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Theme.Palette.wash))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.Palette.hairline))
    }
}

/// A small filled capsule in the brand gradient.
struct BrandButtonStyle: ButtonStyle {
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(large ? Theme.Typography.title : Theme.Typography.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, large ? Theme.Spacing.xl : Theme.Spacing.m)
            .padding(.vertical, large ? Theme.Spacing.s + 2 : Theme.Spacing.xs)
            .background(Capsule().fill(Theme.Palette.brand))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Theme.Motion.pop, value: configuration.isPressed)
    }
}

/// A permission, whether it's granted, and a button to grant it.
struct PermissionRow: View {
    let permission: Permission
    let isGranted: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: permission.symbol)
                .frame(width: 18)
                .foregroundStyle(isGranted ? Theme.Palette.success : Theme.Palette.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.title).font(Theme.Typography.body)
                Text(permission.purpose).font(Theme.Typography.caption).foregroundStyle(Theme.Palette.inkSecondary)
            }
            Spacer()
            if isGranted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Palette.success)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button("Grant") { Task { await permission.request() } }
                    .buttonStyle(BrandButtonStyle())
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

/// While a Yappy window is open the app shows in the Dock and ⌘-Tab, like a normal app; with all of
/// them closed it goes back to living only in the menu bar.
struct DockPresence: ViewModifier {
    @MainActor private static var openWindows = 0

    func body(content: Content) -> some View {
        content
            .background(WindowReader { window in
                // Open on the Space the user is on (a full-screen app included), in front.
                window.collectionBehavior.insert(.moveToActiveSpace)
                window.makeKeyAndOrderFront(nil)
            })
            .onAppear {
                Self.openWindows += 1
                NSApp.setActivationPolicy(.regular)
                NSApp.activate()
            }
            .onDisappear {
                Self.openWindows = max(0, Self.openWindows - 1)
                if Self.openWindows == 0 { NSApp.setActivationPolicy(.accessory) }
            }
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
