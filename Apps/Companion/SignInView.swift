import AuthenticationServices
import StreamplaceKit
import SwiftUI

/// Sign in with an atproto account (Bluesky or any PDS) through the
/// Streamplace node, using the system web authentication sheet.
struct SignInView: View {
    @Environment(CompanionModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var handle = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("alice.bsky.social", text: $handle)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit(signIn)
                } header: {
                    Text("Your handle")
                } footer: {
                    Text("Use your Bluesky or other atproto account. You'll confirm on your account's sign-in page, then come back here. Signing in through \(model.signInNodeURL.host() ?? "Streamplace").")
                }
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                }
                Section {
                    Button(action: signIn) {
                        HStack {
                            Spacer()
                            if working { ProgressView() } else { Text("Continue").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(working || handle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func signIn() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                let client = model.oauthClient()
                let pending = try await client.beginLogin(handle: handle)
                let callback = try await webAuth.authenticate(
                    using: pending.authorizeURL,
                    callbackURLScheme: pending.callbackScheme,
                    preferredBrowserSession: .shared
                )
                let session = try await client.completeLogin(pending, callbackURL: callback)
                try await model.completeSignIn(session)
                dismiss()
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
                // The user closed the sheet; nothing to report.
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// The signed-in account, the Streamplace server, and the paired TV.
struct AccountTab: View {
    @Environment(CompanionModel.self) private var model
    @State private var showSignIn = false
    @State private var custom = ""
    @State private var customError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let me = model.me {
                        HStack(spacing: 14) {
                            AvatarView(url: me.avatar, name: me.name, size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(me.name).font(.headline)
                                Text("@\(me.handle)").font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Not signed in").font(.headline)
                            Text("Sign in with your Bluesky or other atproto account to chat.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        Button { showSignIn = true } label: {
                            Label("Sign In", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                }

                Section {
                    ForEach(NodeSettings.presets, id: \.url) { preset in
                        Button {
                            model.setNode(preset.url)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(preset.name).foregroundStyle(.primary)
                                    Text(preset.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.signInNodeURL == preset.url { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    TextField("Another server", text: $custom)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onSubmit {
                            do {
                                model.setNode(try StreamplaceAPI.normalizeNodeURL(custom))
                                custom = ""
                                customError = nil
                            } catch { customError = error.localizedDescription }
                        }
                    if let customError { Text(customError).font(.caption).foregroundStyle(.red) }
                } header: {
                    Text("Streamplace Server")
                } footer: {
                    Text("While you're connected to an Apple TV, browsing uses the TV's server. Sign-in always uses the server chosen here.")
                }
            }
            .navigationTitle("Account")
            .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
        }
    }
}
