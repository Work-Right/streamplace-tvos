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
                .listRowBackground(Brand.surface)
                if let error {
                    Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }.listRowBackground(Brand.surface)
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
                .listRowBackground(Brand.surface)
            }
            .brandBackground()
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
    @AppStorage("place.stream.lowLatency") private var lowLatency = true
    @AppStorage(Appearance.storageKey) private var appearance = Appearance.system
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
                .listRowBackground(Brand.surface)

                if let me = model.me {
                    ChatColorSection(handle: me.handle).listRowBackground(Brand.surface)
                }

                Section("Appearance") {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                .listRowBackground(Brand.surface)

                Section {
                    Toggle("Low-Latency Playback", isOn: $lowLatency)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Low latency uses WebRTC, about a second behind live. Turn it off for HLS, which supports Picture in Picture. Some streams always use HLS.")
                }
                .listRowBackground(Brand.surface)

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
                .listRowBackground(Brand.surface)
            }
            .brandBackground()
            .navigationTitle("Account")
            .sheet(isPresented: $showSignIn) { SignInView().environment(model) }
        }
    }
}

/// Pick the colour your name shows in chat (`place.stream.chat.profile`).
struct ChatColorSection: View {
    let handle: String
    @Environment(CompanionModel.self) private var model
    @State private var saving: RGB?
    @State private var error: String?

    var body: some View {
        Section {
            HStack {
                Text("@\(handle)")
                    .fontWeight(.semibold)
                    .foregroundStyle(model.chatColor?.color ?? .secondary)
                Text("hello chat!")
            }
            .font(.subheadline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 7), spacing: 10) {
                ForEach(RGB.chatPalette, id: \.self) { rgb in
                    Button { choose(rgb) } label: {
                        Circle()
                            .fill(rgb.color)
                            .frame(height: 32)
                            .overlay {
                                if model.chatColor == rgb {
                                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.white)
                                } else if saving == rgb {
                                    ProgressView().tint(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \(rgb.red), \(rgb.green), \(rgb.blue)")
                    .accessibilityAddTraits(model.chatColor == rgb ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
            .disabled(saving != nil)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("Chat Name Colour")
        }
    }

    private func choose(_ rgb: RGB) {
        saving = rgb
        Task {
            defer { saving = nil }
            do {
                try await model.setChatColor(rgb)
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
