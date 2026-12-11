import StreamplaceKit
import SwiftUI

struct SettingsView: View {
    @Environment(TVAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var customURL = ""
    @State private var customError: String?
    @State private var confirmForget = false
    @State private var customName = ""

    /// One-click names, since typing on a TV remote is slow.
    private static let roomNames = ["Living Room", "Family Room", "Bedroom", "Guest Room", "Kids' Room", "Office", "Den", "Basement"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(NodeSettings.presets, id: \.url) { preset in
                        Button {
                            model.setNode(preset.url)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(preset.name)
                                    Text(preset.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.nodeURL == preset.url { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    TextField("Another server, e.g. 192.168.1.20:38080", text: $customURL)
                        .textContentType(.URL)
                        .autocorrectionDisabled()
                        .onSubmit(applyCustom)
                    if let customError {
                        Text(customError).foregroundStyle(.red).font(.caption)
                    }
                } header: {
                    Text("Streamplace Server")
                } footer: {
                    Text("Currently using \(model.nodeURL.absoluteString). Paired phones switch automatically.")
                }

                Section {
                    ForEach(Self.roomNames, id: \.self) { room in
                        Button {
                            model.setTVName(room)
                        } label: {
                            HStack {
                                Text(room)
                                Spacer()
                                if model.companion.tvName == room { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    TextField("Another name", text: $customName)
                        .autocorrectionDisabled()
                        .onSubmit {
                            if model.setTVName(customName) { customName = "" }
                        }
                    if model.hasCustomTVName {
                        Button("Use Default Name") { model.resetTVName() }
                    }
                } header: {
                    Text("TV Name")
                } footer: {
                    Text("Phones see this TV as “\(model.companion.tvName)”. Paired phones stay paired when you rename it.")
                }

                Section("Paired Devices") {
                    if model.companion.connectedDevices.isEmpty {
                        Text("No devices connected right now.").foregroundStyle(.secondary)
                    }
                    ForEach(model.companion.connectedDevices) { device in
                        Label(device.name, systemImage: "iphone.gen3")
                    }
                    Button("Forget All Paired Devices", role: .destructive) { confirmForget = true }
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    LabeledContent("This Apple TV", value: model.companion.tvName)
                }
            }
            .navigationTitle("Settings")
            .confirmationDialog("Forget all paired devices?", isPresented: $confirmForget) {
                Button("Forget All", role: .destructive) { model.companion.forgetAllDevices() }
            } message: {
                Text("Each iPhone or iPad will need the pairing code again.")
            }
        }
    }

    private func applyCustom() {
        do {
            let url = try StreamplaceAPI.normalizeNodeURL(customURL.contains("://") || !looksLikeLAN(customURL) ? customURL : "http://" + customURL)
            customError = nil
            model.setNode(url)
            customURL = ""
        } catch {
            customError = error.localizedDescription
        }
    }

    /// A bare IP or `.local` host is almost certainly a dev node on plain HTTP.
    /// Bare addresses that should get plain http://: localhost, `.local` names,
    /// IPv4 literals and bracketed IPv6 literals ("[fe80::1]:38080").
    private func looksLikeLAN(_ s: String) -> Bool {
        if s.hasPrefix("[") { return true }
        let host = (s.split(separator: ":").first.map(String.init) ?? s).lowercased()
        return host == "localhost" || host.hasSuffix(".local") || host.allSatisfy { $0.isNumber || $0 == "." }
    }
}
