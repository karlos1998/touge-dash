import AuthenticationServices
import Foundation
import SwiftUI
import WebKit

struct CloudSyncCard: View {
    @ObservedObject var account: CloudAccountService
    @ObservedObject var sync: CloudSyncManager
    @State private var showingAuthentication = false
    @State private var showingDeleteConfirmation = false
    @State private var vehicleName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    CutCornerPanel(cut: 9)
                        .fill(Color.tougeCyan.opacity(0.12))
                    Image(systemName: account.isAuthenticated ? "icloud.fill" : "icloud.slash")
                        .foregroundStyle(account.isAuthenticated ? Color.tougeCyan : .secondary)
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    Text("TOUGE DASH CLOUD")
                        .font(.system(size: 12, weight: .black))
                        .tracking(1)
                    Text(sync.statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                statusBadge
            }

            if let account = account.account {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName)
                            .font(.subheadline.weight(.bold))
                        Text(account.email)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Link("Polityka prywatności", destination: privacyPolicyURL)
                        Button("Wyloguj", systemImage: "rectangle.portrait.and.arrow.right") {
                            Task {
                                await self.account.logout()
                                await sync.accountDidChange()
                            }
                        }
                        Button("Usuń konto", systemImage: "trash", role: .destructive) {
                            showingDeleteConfirmation = true
                        }
                    } label: {
                        Label("Konto", systemImage: "person.crop.circle")
                    }
                    .font(.caption.weight(.bold))
                }

                if sync.state == .waitingForVehicleName {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("NAZWA NOWEGO AUTA")
                            .font(.system(size: 9, weight: .black))
                            .tracking(1)
                            .foregroundStyle(Color.tougeCyan)
                        HStack {
                            TextField("np. Impreza STI", text: $vehicleName)
                                .textInputAutocapitalization(.words)
                                .padding(.horizontal, 12)
                                .frame(height: 42)
                                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                            Button("Dodaj") {
                                let name = vehicleName.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !name.isEmpty else { return }
                                Task { await sync.confirmVehicle(name: name) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.tougeCyan)
                            .foregroundStyle(.black)
                        }
                        Text("To EMULOGGER będzie od teraz rozpoznawany automatycznie.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else if let vehicle = sync.activeVehicle {
                    VStack(alignment: .leading, spacing: 11) {
                        HStack {
                            Label(vehicle.displayName, systemImage: "car.side.fill")
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Button {
                                Task { await sync.syncNow() }
                            } label: {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            .disabled(
                                sync.state == .syncing ||
                                    sync.uploadablePendingItems == 0
                            )
                            .accessibilityLabel("Synchronizuj teraz")
                        }

                        if let progress = sync.progress, sync.state == .syncing {
                            ProgressView(value: progress.fraction)
                                .tint(.tougeCyan)
                            HStack {
                                Text(String(
                                    format: localized("%@ / %@ próbek"),
                                    progress.completedSamples.formatted(),
                                    progress.totalSamples.formatted()
                                ))
                                Spacer()
                                Text(String(format: localized("%@ wysłano"), byteCount(progress.transferredBytes)))
                            }
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.secondary)
                        } else if sync.pendingSessions > 0 || sync.pendingIncidents > 0 || sync.pendingAnnotations > 0 {
                            HStack(spacing: 5) {
                                Text(String(
                                    format: localized("%@ %@"),
                                    sync.pendingSessions.formatted(),
                                    localized(sync.pendingSessions == 1 ? "PRZEJAZD" : "PRZEJAZDY")
                                ))
                                Text("·")
                                Text(String(format: localized("%@ INCYDENTÓW"), sync.pendingIncidents.formatted()))
                                Text("·")
                                Text(String(format: localized("%@ PRÓBEK"), sync.pendingSamples.formatted()))
                                if sync.pendingAnnotations > 0 {
                                    Text("·")
                                    Text(String(format: localized("%@ NOTATEK"), sync.pendingAnnotations.formatted()))
                                }
                                Text("·")
                                Text("OK. \(byteCount(sync.estimatedPendingBytes))")
                            }
                            .font(.system(size: 8, weight: .black))
                            .tracking(0.55)
                            .foregroundStyle(Color.tougeOrange)

                        } else if sync.lastTransferBytes > 0 {
                            Label(String(format: localized("Wysłano %@"), byteCount(sync.lastTransferBytes)), systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.tougeMint)
                        }
                    }
                } else {
                    Text("Połącz się z EMULOGGER, aby przypisać pierwsze auto.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    showingAuthentication = true
                } label: {
                    HStack {
                        Text("Włącz synchronizację online")
                            .font(.subheadline.weight(.black))
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.tougeCyan)
                .foregroundStyle(.black)
            }
        }
        .padding(16)
        .cardSurface(accent: account.isAuthenticated ? .tougeCyan : .gray)
        .sheet(isPresented: $showingAuthentication) {
            CloudAuthenticationView(account: account) {
                showingAuthentication = false
                Task { await sync.accountDidChange() }
            }
        }
        .confirmationDialog(
            "Usunąć konto i dane?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Usuń konto bezpowrotnie", role: .destructive) {
                Task {
                    if await account.deleteAccount() {
                        await sync.accountDidChange()
                    }
                }
            }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Z serwera zostaną usunięte konto, auta, przejazdy, lokalizacje, udostępnienia i aktywne sesje. Lokalna historia na tym iPhonie pozostanie do czasu usunięcia aplikacji.")
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        let failed = if case .failed = sync.state { true } else { false }
        let syncing = sync.state == .syncing
        let active = account.isAuthenticated && sync.state != .offline && !failed
        let color: Color = failed ? .tougeOrange : syncing ? .tougeCyan : active ? .tougeMint : .secondary
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(localized(failed ? "BŁĄD" : syncing ? "SYNC" : active ? "ONLINE" : "LOCAL"))
                .font(.system(size: 8, weight: .black))
                .tracking(0.8)
        }
        .foregroundStyle(color)
    }

    private func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct CloudAuthenticationView: View {
    enum Mode { case login, register }

    private struct CaptchaSubmission: Identifiable {
        let id = UUID()
        let url: URL
        let mode: Mode
        let email: String
        let password: String
        let displayName: String
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var account: CloudAccountService
    let onAuthenticated: () -> Void
    @State private var mode: Mode = .login
    @State private var email = ""
    @State private var password = ""
    @State private var displayName = ""
    @State private var formError: String?
    @State private var captchaSubmission: CaptchaSubmission?
#if DEBUG
    @State private var showingServer = false
#endif
    @StateObject private var webAuthentication = CloudWebAuthenticationSession()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 38, weight: .light))
                            .foregroundStyle(Color.tougeCyan)
                        Text("TOUGE DASH")
                            .font(.title2.weight(.black))
                            .tracking(2)
                        Text(localized(mode == .login ? "Zaloguj się do swojego garażu" : "Utwórz konto"))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 8)

                    Picker("Tryb", selection: $mode) {
                        Text("Logowanie").tag(Mode.login)
                        Text("Nowe konto").tag(Mode.register)
                    }
                    .pickerStyle(.segmented)

                    VStack(spacing: 11) {
                        if mode == .register {
                            TextField("Imię lub nazwa", text: $displayName)
                                .textContentType(.name)
                        }
                        TextField("E-mail", text: $email)
                            .textContentType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.emailAddress)
                            .accessibilityIdentifier("auth-email")
                        SecureField(localized(mode == .login ? "Hasło" : "Hasło · minimum 10 znaków"), text: $password)
                            .textContentType(mode == .login ? .password : .newPassword)
                            .accessibilityIdentifier("auth-password")
                    }
                    .textFieldStyle(CloudTextFieldStyle())

                    if mode == .register, !password.isEmpty {
                        passwordStatus
                    }

                    if let formError {
                        Text(formError)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.tougeOrange)
                            .multilineTextAlignment(.center)
                    }

                    Button {
                        if let validationMessage {
                            formError = validationMessage
                            return
                        }
                        formError = nil
                        account.clearError()
                        guard let url = account.captchaChallengeURL(action: mode == .login ? "login" : "register") else {
                            formError = CloudAPIError.invalidServerAddress.localizedDescription
                            return
                        }
                        captchaSubmission = CaptchaSubmission(
                            url: url, mode: mode, email: email, password: password, displayName: displayName
                        )
                    } label: {
                        Text(localized(account.isWorking ? "ŁĄCZĘ…" : mode == .login ? "ZALOGUJ" : "UTWÓRZ KONTO"))
                            .font(.system(size: 12, weight: .black))
                            .tracking(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.tougeCyan)
                    .foregroundStyle(.black)
                    .disabled(account.isWorking)
                    .accessibilityIdentifier("auth-password-submit")

                    HStack {
                        Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
                        Text("LUB").font(.caption2.weight(.black)).foregroundStyle(.tertiary)
                        Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1)
                    }

                    SignInWithAppleButton(.continue) { request in
                        request.requestedScopes = [.email, .fullName]
                    } onCompletion: { result in
                        Task { await handleApple(result) }
                    }
                    .signInWithAppleButtonStyle(.white)
                    .frame(height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .disabled(account.isWorking)
                    .accessibilityIdentifier("auth-apple")

                    ProviderButton(title: "Kontynuuj przez Google", icon: "G") {
                        Task { await handleWebAuthentication(provider: "google") }
                    }
                    .disabled(account.isWorking)
                    .accessibilityIdentifier("auth-google")

                    if let error = account.lastError {
                        Text(error)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.tougeOrange)
                            .multilineTextAlignment(.center)
                    }

#if DEBUG
                    DisclosureGroup("Adres serwera", isExpanded: $showingServer) {
                        VStack(spacing: 8) {
                            TextField("API · https://api.example.com", text: $account.serverAddress)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .textFieldStyle(CloudTextFieldStyle())
                            TextField("Web · https://app.example.com", text: $account.webAddress)
                                .textInputAutocapitalization(.never)
                                .keyboardType(.URL)
                                .textFieldStyle(CloudTextFieldStyle())
                        }
                        .padding(.top, 8)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
#endif

                    Link("Polityka prywatności", destination: privacyPolicyURL)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.tougeCyan)
                }
                .padding(22)
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
            }
            .background(DashboardBackground())
            .navigationTitle("Konto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Zamknij") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { account.clearError() }
        .onChange(of: mode) {
            password = ""
            formError = nil
            account.clearError()
        }
        .sheet(item: $captchaSubmission) { submission in
            CloudCaptchaSheet(url: submission.url) { token in
                await submit(submission, token: token)
            }
        }
    }

    private func submit(_ submission: CaptchaSubmission, token: String) async {
        let success = if submission.mode == .login {
            await account.login(email: submission.email, password: submission.password, captchaToken: token)
        } else {
            await account.register(
                email: submission.email, password: submission.password,
                displayName: submission.displayName, captchaToken: token
            )
        }
        captchaSubmission = nil
        if success { onAuthenticated() }
    }

    private var validationMessage: String? {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEmail.contains("@") || !trimmedEmail.contains(".") {
            return localized("Podaj poprawny adres e-mail.")
        }
        if password.isEmpty {
            return localized("Podaj hasło.")
        }
        if mode == .register {
            if displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return localized("Podaj nazwę wyświetlaną.")
            }
            if !CloudPasswordPolicy.isValid(password) {
                return localized("Hasło musi mieć 10–72 znaki oraz zawierać literę i cyfrę.")
            }
        }
        return nil
    }

    private var passwordStatus: some View {
        let strength = CloudPasswordPolicy.strength(password)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Siła hasła")
                Spacer()
                Text(strength.label).fontWeight(.bold)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            ProgressView(value: Double(strength.score), total: 4)
                .tint(CloudPasswordPolicy.isValid(password) ? Color.tougeMint : Color.tougeOrange)
            HStack(spacing: 12) {
                passwordRequirement("10–72 znaki", password.count >= 10 && password.count <= 72)
                passwordRequirement("litera", password.rangeOfCharacter(from: .letters) != nil)
                passwordRequirement("cyfra", password.rangeOfCharacter(from: .decimalDigits) != nil)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    }

    private func passwordRequirement(_ title: String, _ met: Bool) -> some View {
        Label(localized(title), systemImage: met ? "checkmark.circle.fill" : "circle")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(met ? Color.tougeMint : .secondary)
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) async {
        do {
            let authorization = try result.get()
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let token = String(data: tokenData, encoding: .utf8) else {
                throw CloudAPIError.invalidResponse
            }
            let name = credential.fullName.map { PersonNameComponentsFormatter().string(from: $0) }
            if await account.signInWithApple(identityToken: token, displayName: name) {
                onAuthenticated()
            }
        } catch let error as ASAuthorizationError where error.code == .canceled {
            return
        } catch {
            account.report(error)
        }
    }

    private func handleWebAuthentication(provider: String) async {
        do {
            let code = try await webAuthentication.authenticate(webAddress: account.webAddress, provider: provider)
            if await account.exchangeMobileHandoff(code: code) {
                onAuthenticated()
            }
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch {
            account.report(error)
        }
    }
}

private struct CloudCaptchaSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL
    let onToken: (String) async -> Void
    @State private var failed = false
    @State private var submitting = false
    @State private var waitingForPage = true

    var body: some View {
        NavigationStack {
            challenge
                .navigationTitle("Weryfikacja antybotowa")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Anuluj") { dismiss() }
                            .disabled(submitting)
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(submitting)
    }

    @ViewBuilder private var challenge: some View {
        if submitting {
            ProgressView(localized("ŁĄCZĘ…"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if failed {
            VStack(spacing: 20) {
                Text(localized("Weryfikacja antybotowa nie powiodła się. Spróbuj ponownie."))
                    .multilineTextAlignment(.center)
                Button("Spróbuj ponownie") {
                    waitingForPage = true
                    failed = false
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        } else {
            CaptchaChallengeWebView(url: url, onToken: { token in
                guard !submitting, !failed else { return }
                submitting = true
                Task { await onToken(token) }
            }, onError: {
                if !submitting { failed = true }
            }, onLoad: {
                waitingForPage = false
            })
            .frame(height: 180)
            .overlay {
                if waitingForPage { ProgressView().allowsHitTesting(false) }
            }
            .task(id: waitingForPage) {
                guard waitingForPage else { return }
                do {
                    try await Task.sleep(for: .seconds(12))
                    if waitingForPage && !submitting { failed = true }
                } catch {
                    // The view was dismissed before the page-loading deadline.
                }
            }
            .accessibilityLabel("Weryfikacja antybotowa")
            .padding()
        }
    }
}

private struct CaptchaChallengeWebView: UIViewRepresentable {
    let url: URL
    let onToken: (String) -> Void
    let onError: () -> Void
    let onLoad: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedHost: url.host, onToken: onToken, onError: onError, onLoad: onLoad)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController.add(context.coordinator, name: "captcha")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) { }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "captcha")
        webView.navigationDelegate = nil
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let allowedHost: String?
        private let onToken: (String) -> Void
        private let onError: () -> Void
        private let onLoad: () -> Void

        init(
            allowedHost: String?,
            onToken: @escaping (String) -> Void,
            onError: @escaping () -> Void,
            onLoad: @escaping () -> Void
        ) {
            self.allowedHost = allowedHost
            self.onToken = onToken
            self.onError = onError
            self.onLoad = onLoad
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.host == allowedHost else { return }
            guard let payload = message.body as? [String: Any],
                  let type = payload["type"] as? String else {
                onError()
                return
            }
            if type == "success", let token = payload["value"] as? String, !token.isEmpty {
                onToken(token)
            } else {
                onError()
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if webView.url?.scheme == "https", webView.url?.host == allowedHost { onLoad() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            reportNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            reportNavigationError(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onError()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse
        ) async -> WKNavigationResponsePolicy {
            if navigationResponse.isForMainFrame,
               let response = navigationResponse.response as? HTTPURLResponse,
               response.statusCode >= 400 {
                onError()
                return .cancel
            }
            return .allow
        }

        private func reportNavigationError(_ error: any Error) {
            let error = error as NSError
            if error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled { onError() }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let target = navigationAction.request.url else {
                return .cancel
            }
            let allowed = target.scheme == "about" || (
                target.scheme == "https" &&
                    (target.host == allowedHost || target.host == "challenges.cloudflare.com")
            )
            if !allowed, navigationAction.targetFrame?.isMainFrame == true { onError() }
            return allowed ? .allow : .cancel
        }
    }
}

private let privacyPolicyURL = URL(string: "https://touge-dash.letscode.it/privacy")!

private struct CloudTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .padding(.horizontal, 14)
            .frame(height: 48)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
    }
}

private struct ProviderButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(icon).font(.headline.weight(.black))
                Text(localized(title)).font(.subheadline.weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
        }
        .buttonStyle(.bordered)
    }
}
