import AuthenticationServices
import SwiftUI

/// The first screen, and all there is until someone signs in.
struct SignInView: View {
    var body: some View {
        Form {
            VStack(alignment: .leading, spacing: 14) {
                Mark()
                Text("Sign in to Navi").font(.title2.bold())
                Text("Use the same account as on the website.").quiet
                SignInButton()
            }.padding(.vertical, 8).panelRow()
        }
        .panels()
        .navigationTitle("Navi")
    }
}

/// Opens the website's sign-in in Apple's own sheet, which leaves nobody signed in there afterwards.
struct SignInButton: View {
    @Environment(Store.self) private var store
    @Environment(\.webAuthenticationSession) private var browser
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: signIn) {
                Text(working ? "Signing in…" : "Sign in").bold().foregroundStyle(Color(.background)).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(working)
            if let problem {
                Label { Text(problem) } icon: { Image(systemName: "exclamationmark.circle").foregroundStyle(Color(.overdue)) }.font(.footnote)
            }
        }
    }
    private func signIn() {
        working = true; problem = nil
        Task {
            do {
                try await store.signIn { page in
                    do { return try await browser.authenticate(using: page, callbackURLScheme: SignIn.scheme, preferredBrowserSession: .ephemeral) }
                    catch ASWebAuthenticationSessionError.canceledLogin { throw SignIn.cancelled }
                }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
            working = false
        }
    }
}
