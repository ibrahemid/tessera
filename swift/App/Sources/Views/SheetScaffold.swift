import SwiftUI

struct SheetAction {
    let title: String
    var enabled = true
    let perform: () -> Void
}

enum SheetWidth {
    static let standard: CGFloat = 400
    static let wide: CGFloat = 440
}

/// A sheet footer: Cancel (bordered, Escape) beside the default button (prominent, Return).
struct SheetButtons {
    var cancel: SheetAction?
    var primary: SheetAction?
    var primaryIsDefault = true

    static func done(_ perform: @escaping () -> Void) -> SheetButtons {
        SheetButtons(primary: SheetAction(title: "Done", perform: perform))
    }

    static func retry(_ retry: @escaping () -> Void, close: @escaping () -> Void) -> SheetButtons {
        SheetButtons(cancel: SheetAction(title: "Done", perform: close),
                    primary: SheetAction(title: "Try Again", perform: retry))
    }

    static func cancel(_ perform: @escaping () -> Void) -> SheetButtons {
        SheetButtons(cancel: SheetAction(title: "Cancel", perform: perform))
    }

    enum Shortcut: Equatable { case cancel, defaultAction }

    struct Placement: Equatable {
        let title: String
        let prominent: Bool
        let shortcut: Shortcut?
        let enabled: Bool
    }

    var cancelPlacement: Placement? {
        cancel.map { Placement(title: $0.title, prominent: false, shortcut: .cancel, enabled: $0.enabled) }
    }

    var primaryPlacement: Placement? {
        primary.map { Placement(title: $0.title, prominent: true, shortcut: primaryIsDefault ? .defaultAction : nil,
                                enabled: $0.enabled) }
    }

    var placements: [Placement] { [cancelPlacement, primaryPlacement].compactMap { $0 } }
}

/// The frame every sheet shares: a left-aligned title, a fixed width, the content and a footer.
struct SheetScaffold<Content: View, Leading: View>: View {
    let title: String
    var width: CGFloat
    let footer: SheetButtons
    @ViewBuilder var content: Content
    @ViewBuilder var leading: Leading

    init(_ title: String, width: CGFloat = SheetWidth.standard, footer: SheetButtons,
         @ViewBuilder content: () -> Content, @ViewBuilder leading: () -> Leading) {
        self.title = title
        self.width = width
        self.footer = footer
        self.content = content()
        self.leading = leading()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Typo.display(18)).foregroundStyle(Palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            content
            HStack(spacing: 10) {
                leading
                Spacer(minLength: 0)
                if let action = footer.cancel, let placement = footer.cancelPlacement {
                    SheetFooterButton(action: action, placement: placement)
                }
                if let action = footer.primary, let placement = footer.primaryPlacement {
                    SheetFooterButton(action: action, placement: placement)
                }
            }
        }
        .padding(20).frame(width: width).background(Palette.background)
    }
}

extension SheetScaffold where Leading == EmptyView {
    init(_ title: String, width: CGFloat = SheetWidth.standard, footer: SheetButtons, @ViewBuilder content: () -> Content) {
        self.init(title, width: width, footer: footer, content: content, leading: { EmptyView() })
    }
}

private struct SheetFooterButton: View {
    let action: SheetAction
    let placement: SheetButtons.Placement

    var body: some View {
        if placement.prominent {
            Button(action.title, action: action.perform)
                .buttonStyle(.borderedProminent).tint(Palette.accentFill)
                .keyboardShortcut(shortcut)
                .disabled(!placement.enabled)
        } else {
            Button(action.title, action: action.perform)
                .buttonStyle(.bordered)
                .keyboardShortcut(shortcut)
                .disabled(!placement.enabled)
        }
    }

    private var shortcut: KeyboardShortcut? {
        switch placement.shortcut {
        case .cancel: .cancelAction
        case .defaultAction: .defaultAction
        case nil: nil
        }
    }
}
