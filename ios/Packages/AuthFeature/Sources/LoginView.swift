import SwiftUI
import CoreKit

/// Staff login screen (phase 2). On success the session is persisted in
/// the SessionStore and `onLogin` flips the root view.
public struct LoginView: View {
    @State private var viewModel: LoginViewModel

    public init(
        auth: AuthServicing,
        sessionStore: SessionStoring,
        onLogin: @escaping @MainActor () -> Void
    ) {
        _viewModel = State(initialValue: LoginViewModel(
            auth: auth,
            sessionStore: sessionStore,
            onLogin: onLogin
        ))
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Restaurant staff") {
                    TextField("Username", text: $viewModel.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Password", text: $viewModel.password)
                        .textContentType(.password)
                }
                Section {
                    Button {
                        Task { await viewModel.submit() }
                    } label: {
                        if viewModel.isSubmitting {
                            ProgressView()
                        } else {
                            Text("Sign in")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(viewModel.isSubmitting)
                }
                if let errorMessage = viewModel.errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Munch POS")
        }
    }
}

#if DEBUG
struct PreviewAuthClient: AuthServicing {
    func login(username: String, password: String) async throws -> StaffSession {
        StaffSession(token: "t", username: username, role: "staff", expiresAt: nil)
    }
}

#Preview {
    LoginView(
        auth: PreviewAuthClient(),
        sessionStore: InMemorySessionStore(),
        onLogin: {}
    )
}
#endif
