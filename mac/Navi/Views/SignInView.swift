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
    /// False where another button is already the main one.
    var isMain = true
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if isMain { button.buttonStyle(MainButton()) } else { button }
            }.disabled(store.isSigningIn)
            if let problem {
                Label { Text(problem).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(Color.overdue) }.font(.callout)
            }
        }
    }
    private var button: some View { Button(store.isSigningIn ? "Signing In…" : "Sign In", action: signIn) }
    private func signIn() {
        problem = nil
        Task {
            do { try await store.signIn(with: browser) } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}

/// For a sheet, which covers the button in the sidebar. What was typed stays.
struct SignInAgain: View {
    @Environment(Store.self) private var store
    var body: some View {
        if store.needsSignIn {
            PanelBox {
                Notice(text: "You're signed out of Navi. Sign in again, then save. What you typed stays here.", icon: "person.crop.circle.badge.exclamationmark")
                SignInButton(isMain: false).padding([.horizontal, .bottom], 12)
            }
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
