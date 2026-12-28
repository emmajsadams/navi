import SwiftUI

/// The pieces every screen is made of. Colours and layout follow docs/design.md.
struct PanelBox<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: .rect(cornerRadius: 10))
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.line) }
    }
}
struct Hairline: View { var body: some View { Rectangle().fill(Color.line).frame(height: 1).accessibilityHidden(true) } }

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Color.inkQuiet).padding(.leading, 4).accessibilityAddTraits(.isHeader) }
}

/// The one filled button on a screen.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.fontWeight(.medium).padding(.horizontal, 14).padding(.vertical, 5)
            .foregroundStyle(enabled ? Color.paper : .inkQuiet)
            .background(enabled ? Color.accent : .line, in: .rect(cornerRadius: 7))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(.rect)
    }
}

extension View {
    /// Fills the button, unless another one on the screen matters more.
    @ViewBuilder func mainButton(_ isMain: Bool = true) -> some View { if isMain { buttonStyle(MainButton()) } else { self } }
}

/// Marks the selected row in the column that the arrow keys move through.
struct KeyboardHere: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) { if on { Capsule().fill(Color.accent).frame(width: 3).padding(.vertical, 6).padding(.leading, 2).accessibilityHidden(true) } }
    }
}

/// Wraps for a dialog that shows `text` until it is dismissed.
struct FailureAlert: ViewModifier {
    @Binding var text: String?
    func body(content: Content) -> some View {
        content.alert("That didn't work", isPresented: Binding { text != nil } set: { if !$0 { text = nil } }, presenting: text) { _ in
            Button("OK") {}
        } message: { Text($0) }
    }
}

struct Notice: View {
    let text: String, icon: String
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon).foregroundStyle(Color.overdue) }
            .font(.callout).foregroundStyle(Color.ink).padding(12).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Nothing: View {
    let title: String, detail: String
    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.title3.weight(.medium)).foregroundStyle(Color.ink)
            Text(detail).foregroundStyle(Color.inkQuiet).multilineTextAlignment(.center)
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
