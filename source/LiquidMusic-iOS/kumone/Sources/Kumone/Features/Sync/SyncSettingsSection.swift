import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject private var sync = SyncService.shared
    @State private var showDirectoryPicker = false
    @State private var connectionError: String?
    @State private var passphraseMode: LoginPassphraseMode?

    private var errorMessage: String? { connectionError ?? sync.errorMessage }

    var body: some View {
        Section("iCloud") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Sync", isOn: Binding(
                    get: { sync.enabled },
                    set: { enabled in
                        Task {
                            connectionError = nil
                            if enabled {
                                do { showDirectoryPicker = try await !sync.enable() }
                                catch is CancellationError { return }
                                catch { connectionError = error.localizedDescription }
                            } else { await sync.disable() }
                        }
                    }
                ))
                Text("Continue playback and sync settings across devices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            #if !os(iOS)
            if sync.enabled {
                Toggle("Sync Sign-in", isOn: Binding(
                    get: { sync.loginEnabled },
                    set: { enabled in
                        // Nothing is shared until this device holds the folder's key.
                        if enabled, sync.loginKeyState != .unlocked {
                            passphraseMode = sync.loginKeyState == .unset ? .create : .unlock
                        } else {
                            Task { await sync.setLoginEnabled(enabled) }
                        }
                    }
                ))

                Text("Allow connected devices to sign in to this account. Sign-in details are encrypted with your sync password.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if sync.loginEnabled, sync.connected { passphraseButtons }
            }
            #endif
            if !sync.connected, sync.enabled || errorMessage != nil {
                Button("Reconnect") {
                    showDirectoryPicker = true
                }
                #if os(macOS)
                .controlSize(.small)
                #endif
            }
            if let error = errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .loginPassphraseAlert(mode: $passphraseMode) { mode, passphrase, confirmation in
            Task {
                connectionError = nil
                do {
                    switch mode {
                    case .create: try await sync.createLoginKey(passphrase: passphrase, confirmation: confirmation)
                    case .unlock: try await sync.unlockLogin(passphrase: passphrase)
                    }
                    if !sync.loginEnabled { await sync.setLoginEnabled(true) }
                } catch is CancellationError {
                } catch { connectionError = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $showDirectoryPicker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let directory):
                connectionError = nil
                Task { await sync.connect(to: directory) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    connectionError = error.localizedDescription
                }
            }
        }
    }

    @ViewBuilder
    private var passphraseButtons: some View {
        HStack {
            switch sync.loginKeyState {
            case .unset:
                Button("Set Sync Password") { passphraseMode = .create }
            case .locked:
                Button("Enter Sync Password") { passphraseMode = .unlock }
                // A forgotten passphrase is replaced, not recovered.
                Button("Reset Sync Password") { passphraseMode = .create }
            case .unlocked:
                Button("Change Sync Password") { passphraseMode = .create }
            }
        }
        #if os(macOS)
        .controlSize(.small)
        #endif
    }
}
