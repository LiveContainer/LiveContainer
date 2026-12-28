import SwiftUI
import UIKit

struct GitTokenSettingsView: View {
    var provider: GitReleaseImport.Provider = .github
    @State private var token = ""
    @State private var isSaved = false
    @State private var error: String?
    @FocusState private var tokenFocused: Bool
    @State private var confirmRemoval = false

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section {
                    HStack(spacing: 12) {
                        SecureField(isSaved ? "Replacement token" : "Paste your token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($tokenFocused)
                            .submitLabel(.done)
                            .onSubmit(save)
                            .frame(maxWidth: .infinity)
                        pasteButton
                    }
                    .id("token-entry")
                    Button("Save Token", action: save)
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                } header: {
                    Text(isSaved ? "Token saved" : "No token saved")
                } footer: {
                    Text("Optional. Uses \(provider.name)’s authenticated request limits. Stored on this device and sent only to \(provider.name)’s API.")
                }

                Section {
                    Link(destination: provider.createTokenURL) {
                        Label("Create a \(provider.name) Token", systemImage: "arrow.up.right")
                    }
                } header: {
                    Text(provider == .github ? "Get a fine-grained token" : "Get a personal access token")
                } footer: {
                    Text("\(tokenSetupStart)Name the token LiveContainer and set an expiration. \(tokenPermissions) Create the token, then copy and paste it above.")
                }

                if isSaved {
                    Section {
                        Button("Remove Token", role: .destructive) {
                            tokenFocused = false
                            confirmRemoval = true
                        }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if tokenFocused {
                    withAnimation { scroll.scrollTo("token-entry", anchor: .top) }
                }
            }
        }
        .navigationTitle("\(provider.name) Token")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Remove Token?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Token", role: .destructive, action: remove)
        } message: {
            Text("LiveContainer will use \(provider.name) without a token. This won’t revoke it on \(provider.name).")
        }
        .onAppear { refreshSavedStatus() }
        .onDisappear { token = "" }
    }

    private var tokenSetupStart: String {
        switch provider {
        case .github: return ""
        case .gitlab: return "Choose Generate token → Legacy token. "
        }
    }

    private var tokenPermissions: String {
        switch provider {
        case .github: return "Choose Public repositories (read-only) and leave extra permissions off."
        case .gitlab: return "Select only the read_api scope."
        }
    }

    @ViewBuilder
    private var pasteButton: some View {
        if #available(iOS 16, *) {
            PasteButton(payloadType: String.self) { values in
                if let value = values.first { paste(value) }
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Paste Token")
            .fixedSize()
        } else {
            Button {
                if let value = UIPasteboard.general.string { paste(value) }
            } label: {
                Label("Paste Token", systemImage: "clipboard")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Paste Token")
        }
    }

    private func paste(_ value: String) {
        token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
    }

    private func refreshSavedStatus() {
        isSaved = GitTokenStore.read(provider: provider) != nil
    }

    private func save() {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try GitTokenStore.save(token, provider: provider)
            tokenFocused = false
            token = ""
            isSaved = true
            self.error = nil
        } catch GitTokenStore.StorageError.invalid {
            self.error = "Paste a \(provider.name) token that starts with \(provider.tokenPrefix)."
        } catch {
            self.error = "Couldn’t save to the Keychain. Your previous token, if any, was kept."
        }
    }

    private func remove() {
        do {
            try GitTokenStore.remove(provider: provider)
            tokenFocused = false
            token = ""
            isSaved = false
            self.error = nil
        } catch {
            self.error = "Couldn’t remove the saved token. Try again."
        }
    }
}
