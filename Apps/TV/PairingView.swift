import StreamplaceKit
import SwiftUI

/// Shows the pairing code. Pairing only accepts codes while this screen is up.
struct PairingView: View {
    @Environment(TVAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var justPaired: String?

    var body: some View {
        let server = model.companion
        HStack(alignment: .center, spacing: 120) {
            VStack(alignment: .leading, spacing: 36) {
                Label("Pair iPhone or iPad", systemImage: "iphone.gen3").font(.title2).fontWeight(.bold)
                step(1, "Install **Oxbow Remote** on your iPhone or iPad.")
                step(2, "Open it on the same Wi‑Fi network as this Apple TV, then choose **\(server.tvName)**.")
                step(3, "Enter the code shown here.")
                if !server.connectedDevices.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Connected").font(.headline).foregroundStyle(.secondary)
                        ForEach(server.connectedDevices) { device in
                            Label(device.name, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
                if let error = server.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow).font(.callout)
                }
            }
            .frame(maxWidth: 820, alignment: .leading)

            VStack(spacing: 32) {
                if let name = justPaired {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 140)).foregroundStyle(.green)
                    Text("\(name) is paired").font(.title3)
                } else if server.pairingClosedForAbuse {
                    Image(systemName: "hand.raised.fill").font(.system(size: 120)).foregroundStyle(.yellow)
                    Text("Too many wrong codes").font(.title3)
                    Button("Show a New Code") { server.openPairing() }
                } else {
                    CodeDigits(code: server.pairingCode)
                    Text(server.isAdvertising ? "Waiting for your device…" : "Starting…")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 640)
        }
        .padding(100)
        .onAppear { server.openPairing() }
        .onDisappear { server.closePairing() }
        .onChange(of: server.lastPairedDevice) { _, device in
            guard let device else { return }
            justPaired = device.name
            Task {
                try? await Task.sleep(for: .seconds(2))
                dismiss()
            }
        }
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text("\(n)")
                .font(.headline)
                .foregroundStyle(Brand.onAccent)
                .frame(width: 52, height: 52)
                .background(Brand.accent, in: Circle())
            Text(text).font(.body)
        }
    }
}

struct CodeDigits: View {
    let code: String

    var body: some View {
        HStack(spacing: 18) {
            ForEach(Array(code.enumerated()), id: \.offset) { _, ch in
                Text(String(ch))
                    .font(.system(size: 96, weight: .bold, design: .rounded).monospacedDigit())
                    .frame(width: 110, height: 150)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .contentTransition(.numericText())
        .animation(.snappy, value: code)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing code \(code.map(String.init).joined(separator: " "))")
    }
}
