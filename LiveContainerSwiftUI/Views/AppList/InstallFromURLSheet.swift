import SwiftUI
import UIKit

struct InstallFromURLSheet: View {
    enum Choice {
        case direct(String)
        case directGit(GitReleaseImport.DirectAsset, addSource: Bool)
        case manifest(String)
        case gitSource(GitReleaseImport.Repository, GitReleaseImport.Release, GitReleaseImport.Asset, addSource: Bool)
    }

    private struct ReleaseResult {
        let repository: GitReleaseImport.Repository
        let release: GitReleaseImport.Release
        let isSavedSource: Bool
    }

    let onCancel: () -> Void
    let onInstall: (Choice) -> Void

    @State private var address = ""
    @State private var errorMessage: String?
    @State private var gitSource: ReleaseResult?
    @State private var selected: GitReleaseImport.Asset?
    @State private var addToSources = false
    @State private var lookup: Task<Void, Never>?
    @FocusState private var addressFocused: Bool

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }
                .navigationViewStyle(.stack)
        }
    }

    private var content: some View {
        Form {
            if let gitSource {
                releaseOptions(gitSource)
            } else {
                Section {
                    TextField("IPA or Git repository URL", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($addressFocused)
                        .disabled(lookup != nil)
                        .onChange(of: address) { _ in
                            errorMessage = nil
                            addToSources = false
                        }
                        .onSubmit(primaryAction)
                } footer: {
                    Text("Paste a direct IPA link or a public repo URL from GitHub or GitLab.")
                }
                if let directAsset {
                    Section {
                        if directAsset.repository.map({ GitReleaseImport.isSaved($0) }) == true {
                            Label("Already in Sources", systemImage: "checkmark")
                                .foregroundStyle(.secondary)
                        } else {
                            Toggle("Add to Sources", isOn: $addToSources)
                        }
                    }
                }
            }
            if lookup != nil {
                Section { ProgressView("Looking up releases…") }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
        }
        .navigationTitle("lc.appList.installFromUrl".loc)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("lc.common.cancel".loc, role: .cancel, action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(primaryTitle, action: primaryAction)
                    .disabled(primaryDisabled)
            }
        }
        .onAppear { if gitSource == nil { addressFocused = true } }
        .onDisappear { lookup?.cancel() }
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var directAsset: GitReleaseImport.DirectAsset? {
        GitReleaseImport.DirectAsset(trimmedAddress)
    }

    private var primaryTitle: String {
        if gitSource == nil, case .repository = GitReleaseImport.installTarget(for: trimmedAddress) {
            return "lc.common.continue".loc
        }
        return "lc.common.install".loc
    }

    private var primaryDisabled: Bool {
        lookup != nil || (gitSource == nil ? trimmedAddress.isEmpty : selected == nil)
    }

    @ViewBuilder
    private func releaseOptions(_ result: ReleaseResult) -> some View {
        Section {
            ForEach(result.release.assets, id: \.name) { asset in
                Button {
                    selected = asset
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: Self.wrappedFilename(asset.name))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(minWidth: 24, alignment: .trailing)
                            .opacity(selected == asset ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: asset.name))
                .accessibilityAddTraits(selected == asset ? .isSelected : [])
            }
        } header: {
            Text(verbatim: "\(result.repository.displayName(publishedName: nil)) · \(result.release.tag_name)")
                .lineLimit(2)
        }
        Section {
            if result.isSavedSource {
                Label("Already in Sources", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Toggle("Add to Sources", isOn: $addToSources)
            }
            Button("Edit URL") {
                gitSource = nil
                selected = nil
                addToSources = false
                addressFocused = true
            }
        }
    }

    private func primaryAction() {
        guard !primaryDisabled else { return }
        if let gitSource, let selected {
            onInstall(.gitSource(gitSource.repository, gitSource.release, selected, addSource: gitSource.isSavedSource || addToSources))
            return
        }
        let input = trimmedAddress
        guard let url = URL(string: input), url.scheme != nil else {
            errorMessage = "lc.appList.urlInvalidError".loc
            return
        }
        addressFocused = false
        errorMessage = nil
        switch GitReleaseImport.installTarget(for: input) {
        case .direct:
            if let directAsset {
                onInstall(.directGit(directAsset,
                                     addSource: addToSources || directAsset.repository.map({ GitReleaseImport.isSaved($0) }) == true))
            } else {
                onInstall(.direct(input))
            }
        case .invalidGitAttachment:
            errorMessage = "lc.appList.urlInvalidError".loc
        case .manifest:
            onInstall(.manifest(input))
        case .repository(let repository):
            lookup = Task { @MainActor in
                defer { lookup = nil }
                do {
                    let release = try await GitReleaseImport.load(repository)
                    guard !Task.isCancelled else { return }
                    let canonical = release.repositoryURL.flatMap { try? GitReleaseImport.Repository($0) } ?? repository
                    gitSource = ReleaseResult(repository: repository, release: release,
                                         isSavedSource: GitReleaseImport.isSaved(repository) || GitReleaseImport.isSaved(canonical))
                    selected = release.assets.count == 1 ? release.assets.first : nil
                } catch {
                    guard !Task.isCancelled else { return }
                    errorMessage = GitReleaseImport.lookupMessage(error, provider: repository.provider)
                }
            }
        }
    }

    // The displayed string can break at separators; the asset name stays unchanged.
    static func wrappedFilename(_ filename: String) -> String {
        filename.reduce(into: "") { output, character in
            output.append(character)
            if "._-".contains(character) { output.append("\u{200B}") }
        }
    }
}

final class InstallFromURLSheetController: UIHostingController<InstallFromURLSheet> {
    private var isFinishing = false

    init(onInstall: @escaping (InstallFromURLSheet.Choice) -> Void) {
        super.init(rootView: InstallFromURLSheet(onCancel: {}, onInstall: { _ in }))
        rootView = InstallFromURLSheet(onCancel: { [weak self] in self?.dismiss(animated: true) },
                                      onInstall: { [weak self] choice in
            guard let self, !self.isFinishing else { return }
            self.isFinishing = true
            self.dismiss(animated: true) { onInstall(choice) }
        })
        modalPresentationStyle = .pageSheet
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) is unavailable") }
}
