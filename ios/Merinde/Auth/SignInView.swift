import AuthenticationServices
import SwiftUI

/// First screen for signed-out users: Sign in with Apple, or email and password.
struct SignInView: View {
    @Environment(AuthModel.self) private var auth
    @Environment(\.colorScheme) private var colorScheme

    @State private var mode = SignInMode.signIn
    @State private var email = ""
    @State private var password = ""
    @FocusState private var isTyping: Bool
    /// The raw nonce of the Apple request in flight; its SHA-256 went to Apple.
    @State private var appleNonce = ""

    private var canSubmit: Bool {
        SignInForm.canSubmit(mode: mode, email: email, password: password)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                header
                appleButton
                Text("or")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
                emailForm
                messages
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.paper.ignoresSafeArea())
    }

    private var header: some View {
        VStack(spacing: 8) {
            Text("Merinde")
                .font(.largeTitle.bold())
                .fontDesign(.serif)
                .foregroundStyle(Color.ink)
            Text("Food packed for the road")
                .font(.subheadline)
                .foregroundStyle(Color.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 32)
        .accessibilityElement(children: .combine)
    }

    private var appleButton: some View {
        SignInWithAppleButton(.signIn) { request in
            let nonce = AppleNonce.random()
            appleNonce = nonce
            request.requestedScopes = [.email]
            request.nonce = AppleNonce.sha256(nonce)
        } onCompletion: { result in
            handleApple(result)
        }
        .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
        .frame(height: 50)
        .disabled(auth.isWorking)
    }

    private var emailForm: some View {
        VStack(spacing: 12) {
            Picker("Account", selection: $mode) {
                ForEach(SignInMode.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { auth.clearMessages() }

            TextField("Email", text: $email)
                .textContentType(.emailAddress)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isTyping)
                .fieldStyle()

            SecureField("Password", text: $password)
                .textContentType(mode == .signUp ? .newPassword : .password)
                .focused($isTyping)
                .fieldStyle()

            if mode == .signUp {
                Text("Password needs at least 8 characters.")
                    .font(.footnote)
                    .foregroundStyle(Color.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button {
                Task { await submit() }
            } label: {
                Group {
                    if auth.isWorking {
                        ProgressView()
                    } else {
                        Text(mode.title)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmit || auth.isWorking)
        }
    }

    @ViewBuilder
    private var messages: some View {
        if let error = auth.errorMessage {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.callout)
                .foregroundStyle(Color.beet)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let info = auth.infoMessage {
            Label(info, systemImage: "envelope")
                .font(.callout)
                .foregroundStyle(Color.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func submit() async {
        // The keyboard would cover the message under the button.
        isTyping = false
        switch mode {
        case .signIn: await auth.signIn(email: email, password: password)
        case .signUp: await auth.signUp(email: email, password: password)
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let token = String(data: tokenData, encoding: .utf8)
            else {
                auth.report(ASAuthorizationError(.invalidResponse), action: .apple)
                return
            }
            let nonce = appleNonce
            Task { await auth.signInWithApple(idToken: token, nonce: nonce) }
        case .failure(let error):
            // Closing the Apple sheet is not an error.
            if (error as? ASAuthorizationError)?.code == .canceled { return }
            auth.report(error, action: .apple)
        }
    }
}

private extension View {
    /// Text field look: Card fill, continuous 12 pt corners ([design system](../../../docs/design/design-system.md#spacing-and-shape)).
    func fieldStyle() -> some View {
        padding(12)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

#if DEBUG
#Preview {
    SignInView()
        .environment(AuthModel(service: PreviewAuthService()))
}
#endif
