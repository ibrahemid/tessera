import AppKit
import SwiftUI
import TesseraCore

struct TrashRow: View {
    @ObservedObject var ticker: Ticker
    let account: Account
    var selected = false
    var compact = false
    var hovering = false
    var onClick: (RowClick) -> Void

    var body: some View {
        TrashRowView(account: account,
                     deletedLabel: TrashDate.label(deletedAt: account.deletedAt, now: ticker.now),
                     selected: selected,
                     compact: compact,
                     hovering: hovering,
                     onClick: onClick)
    }
}

struct TrashRowView: View {
    let account: Account
    let deletedLabel: String
    var selected = false
    var compact = false
    var onClick: (RowClick) -> Void
    @State private var hovering: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .title) private var glyphBase: CGFloat = 40

    init(account: Account, deletedLabel: String, selected: Bool = false, compact: Bool = false,
         hovering: Bool = false, onClick: @escaping (RowClick) -> Void) {
        self.account = account
        self.deletedLabel = deletedLabel
        self.selected = selected
        self.compact = compact
        self.onClick = onClick
        _hovering = State(initialValue: hovering)
    }

    private var metrics: RowLayout.Metrics { RowLayout.metrics(compact: compact) }
    private var glyphSize: CGFloat { glyphBase * metrics.glyph / 40 }
    private var rowFill: Color {
        if selected { return Palette.accentWash }
        return hovering ? Palette.surfaceHi : .clear
    }

    private var accessibilityName: String {
        account.issuer.isEmpty || account.account.isEmpty
            ? account.displayName : "\(account.issuer), \(account.account)"
    }

    var body: some View {
        Button(action: { onClick(RowClick(modifiers: NSApp?.currentEvent?.modifierFlags ?? [])) }) {
            rowContent
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(rowFill))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(contrast == .increased ? Palette.accentInk : Palette.accentSoft,
                                    lineWidth: contrast == .increased ? 1.5 : 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("TrashRow")
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(deletedLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var rowContent: some View {
        HStack(spacing: metrics.spacing) {
            GlyphSquare(account: account, size: glyphSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(Typo.label(compact ? 13.5 : 14.5, .semibold))
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                if !account.issuer.isEmpty && !account.account.isEmpty {
                    Text(account.account)
                        .font(Typo.label(compact ? 11 : 12))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: RowLayout.spacerMinimum)
            Text(deletedLabel)
                .font(Typo.label(compact ? 11 : 12))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.horizontal, metrics.padding)
        .padding(.vertical, compact ? 11 : 13)
    }
}
