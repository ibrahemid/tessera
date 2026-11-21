import SwiftUI

/// A labelled secure field whose show toggle displays the typed text while input stays in the secure field.
struct PassphraseField: View {
    @EnvironmentObject private var model: AppModel
    let label: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding?
    var onSubmit: () -> Void = {}
    @State private var isShown = false

    init(_ label: String, text: Binding<String>, focus: FocusState<Bool>.Binding? = nil, onSubmit: @escaping () -> Void = {}) {
        self.label = label
        _text = text
        self.focus = focus
        self.onSubmit = onSubmit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(Typo.label(11, .medium)).foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            FieldBox {
                HStack(spacing: 8) {
                    secureField
                        .overlay(alignment: .leading) { if isShown { revealed } }
                    Button { isShown.toggle() } label: {
                        Image(systemName: isShown ? "eye.slash" : "eye").font(Typo.label(12))
                    }
                    .buttonStyle(.plain).foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel(Self.toggleTitle(for: label, shown: isShown))
                    .help(isShown ? "Hide the \(label.lowercased())" : "Show the \(label.lowercased())")
                }
            }
        }
        .onDisappear { isShown = false }
        .onChange(of: model.isLocked) { _, locked in if locked { isShown = false } }
    }

    @ViewBuilder private var secureField: some View {
        let field = SecureField(label, text: $text, prompt: Text(verbatim: "")).onSubmit(onSubmit)
        if let focus { field.focused(focus) } else { field }
    }

    private var revealed: some View {
        Text(verbatim: text).font(Typo.label(13)).foregroundStyle(Palette.textPrimary)
            .lineLimit(1).truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surfaceHi)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    #if DEBUG
    func showingText() -> PassphraseField {
        var field = self
        field._isShown = State(initialValue: true)
        return field
    }
    #endif

    static func toggleTitle(for label: String, shown: Bool) -> String {
        "\(shown ? "Hide" : "Show") \(label.capitalized)"
    }
}
