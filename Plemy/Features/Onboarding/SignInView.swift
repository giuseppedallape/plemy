import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "music.note.house.fill")
                .font(.system(size: 76))
                .foregroundStyle(.tint)
                .symbolEffect(.bounce, options: .nonRepeating)

            Text("Welcome to Plemy")
                .font(.largeTitle.bold())

            Text("Your Plex music library, at home on all your Apple devices.")
                .font(.title3)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)

            Spacer()

            if case .awaitingApproval = app.phase {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Approve Plemy on plex.tv to continue.")
                        .multilineTextAlignment(.center)
                    Button("Open plex.tv Again") { app.reopenSignInPage() }
                        .buttonStyle(.glass)
                    Button("Cancel", role: .cancel) { app.cancelSignIn() }
                }
            } else {
                Button {
                    app.signIn()
                } label: {
                    Text("Sign In with Plex")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
            }
        }
        .padding(32)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
