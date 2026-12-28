import AuthenticationServices
import SwiftUI

/// The first screen, and all there is until someone signs in.
struct SignInView: View {
    var body: some View {
        PanelBox {
            VStack(alignment: .leading, spacing: 12) {
                Mark()
                Text("Sign in to Navi").font(.title2.bold())
                Text("Use the same account as on the website.").foregroundStyle(Color.inkQuiet)
                SignInButton().padding(.top, 4)
            }.padding(24)
        }
        .frame(width: 380).frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Navi")
    }
}

/// Opens the website's sign-in. What goes wrong is said under the button.
struct SignInButton: View {
    @Environment(Store.self) private var store
    @Environment(\.webAuthenticationSession) private var browser
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(working ? "Signing In…" : "Sign In", action: signIn).buttonStyle(MainButton()).disabled(working)
            if let problem {
                Label { Text(problem).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.overdue) }.font(.callout)
            }
        }
    }
    private func signIn() {
        working = true; problem = nil
        Task {
            do { try await store.signIn(with: browser) } catch is CancellationError {} catch { problem = error.localizedDescription }
            working = false
        }
    }
}

/// The wires from the icon.
private struct Mark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 100, y: size.width / 100)
            context.translateBy(x: 0, y: -12)
            for (from, bend, to) in [(28.0, 47.0, 21.0), (46, 66, 39), (64, 86, 58)] {
                var wire = Path()
                wire.move(to: CGPoint(x: 4, y: from))
                wire.addQuadCurve(to: CGPoint(x: 96, y: to), control: CGPoint(x: 50, y: bend))
                context.stroke(wire, with: .color(.ink), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            }
            context.fill(Path(ellipseIn: CGRect(x: 57, y: 44.2, width: 18, height: 18)), with: .color(.accent))
        }.frame(width: 64, height: 49).accessibilityHidden(true)
    }
}
