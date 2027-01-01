import Foundation

extension GitReleaseImport {
    static let sourceURLsKey = "LCAltStoreSourceURLs"
    // Keep these defaults keys and notification name stable for existing installs.
    static let sourceAdded = Notification.Name("LCGitHubSourceAdded")

    static func isSaved(_ repository: Repository, defaults: UserDefaults = .standard) -> Bool {
        let addresses = defaults.stringArray(forKey: sourceURLsKey) ?? []
        return addresses.contains { address in
            (try? Repository(address))?.sourceURL == repository.sourceURL
        }
    }

    @discardableResult
    static func saveSource(_ repository: Repository, defaults: UserDefaults = .standard) -> Bool {
        guard !isSaved(repository, defaults: defaults) else { return false }
        var addresses = defaults.stringArray(forKey: sourceURLsKey) ?? []
        addresses.append(repository.sourceURL.absoluteString)
        defaults.set(addresses, forKey: sourceURLsKey)
        NotificationCenter.default.post(name: sourceAdded, object: repository.sourceURL)
        return true
    }

    static let receiptsKey = "LCGitHubSourceReceipts"

    struct Selection: Codable, Equatable {
        let repository: String
        let asset: String
        let tag: String
        let publishedAt: Date?
    }

    /// Codable because the Sources add-on and app compile the shared code into separate modules.
    struct InstallContext: Codable, Equatable {
        static let notificationKey = "gitReleaseInstallContext"

        let selection: Selection?
        let integrity: Integrity

        init(repository: Repository, release: Release, asset: Asset, trackSource: Bool, verifiedIntegrity: Integrity? = nil) {
            selection = trackSource ? Selection(repository: repository.sourceURL.absoluteString,
                                                asset: asset.name, tag: release.tag_name,
                                                publishedAt: release.published_at) : nil
            integrity = verifiedIntegrity ?? asset.integrity
        }
    }

    struct Receipt: Codable, Equatable {
        let selection: Selection
        let bundleIdentifier: String
        var installedVersion: String? = nil

        func matchingAsset(in release: Release) -> Asset? {
            if let exact = release.assets.first(where: { $0.name == selection.asset }) { return exact }
            let matches = release.assets.filter { asset in
                matchesVariant(filename: asset.name, tag: release.tag_name)
            }
            return matches.count == 1 ? matches.first : nil
        }

        func matchesVariant(filename: String, tag: String) -> Bool {
            if selection.asset == filename { return true }
            let previousTag = selection.tag.isEmpty ? installedVersion ?? "" : selection.tag
            guard let previous = VersionedFilename(selection.asset, tag: previousTag),
                  let next = VersionedFilename(filename, tag: tag) else { return false }
            return previous == next
        }

        func isUpdate(_ release: Release, asset: Asset, installed: InstalledApp?) -> Bool {
            guard let installed, installed.id == bundleIdentifier, matchingAsset(in: release) == asset else { return false }
            // Only compare versions if this source's tags agree with its known
            // packaged version, or a legacy receipt predates automatic tracking.
            let comparable = selection.tag.isEmpty || installedVersion == nil
                || Self.compareVersions(selection.tag, installedVersion ?? "") == .orderedSame
            if comparable, let checked = Self.compareVersions(release.tag_name, installed.version) {
                return checked == .orderedDescending
            }
            return installedVersion == installed.version && isNewerRelease(release)
        }

        static func compareVersions(_ tag: String, _ installed: String) -> ComparisonResult? {
            guard let candidate = NumericVersion(tag, isReleaseTag: true),
                  let current = NumericVersion(installed, isReleaseTag: false) else { return nil }
            if candidate == current { return .orderedSame }
            return candidate < current ? .orderedAscending : .orderedDescending
        }

        private func isNewerRelease(_ release: Release) -> Bool {
            guard selection.tag != release.tag_name,
                  let previous = selection.publishedAt, let latest = release.published_at else { return false }
            return latest > previous
        }
    }

    struct InstalledApp: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        let version: String
        var iconPNG: Data? = nil
    }

    static let requestInstalledApps = Notification.Name("LCGitSourceRequestInstalledApps")
    static let installedAppsResponse = Notification.Name("LCGitSourceInstalledAppsResponse")

    static func receipts(from data: Data) -> [String: Receipt] {
        (try? JSONDecoder().decode([String: Receipt].self, from: data)) ?? [:]
    }

    static func repositoryReceipts(from data: Data, repositories: [String]) -> [Receipt] {
        receipts(from: data).values.filter { repositories.contains($0.selection.repository) }
    }

    static func receipt(for asset: Asset, release: Release, among receipts: [Receipt]) -> Receipt? {
        let matches = receipts.filter { $0.matchingAsset(in: release) == asset }
        return matches.count == 1 ? matches.first : nil
    }

    static func record(_ selection: Selection, bundleIdentifier: String, installedVersion: String? = nil, defaults: UserDefaults = .standard) {
        var entries = receipts(from: defaults.data(forKey: receiptsKey) ?? Data())
        // Legacy entries used just the repository URL. Remove the previous
        // receipt for this exact app, not those of other apps from this repo.
        entries = entries.filter {
            $0.value.selection.repository != selection.repository || $0.value.bundleIdentifier != bundleIdentifier
        }
        let key = selection.repository + "|" + bundleIdentifier
        entries[key] = Receipt(selection: selection, bundleIdentifier: bundleIdentifier, installedVersion: installedVersion)
        if let encoded = try? JSONEncoder().encode(entries) {
            defaults.set(encoded, forKey: receiptsKey)
        }
    }

    static func verifiedInstalledArtwork(for asset: Asset, release: Release, receipts: [Receipt],
                                         installed: [InstalledApp]) -> Data? {
        guard let receipt = receipt(for: asset, release: release, among: receipts),
              !receipt.selection.tag.isEmpty, receipt.installedVersion != nil else { return nil }
        let matches = installed.filter { $0.id == receipt.bundleIdentifier }
        guard matches.count == 1, matches.first?.version == receipt.installedVersion,
              let data = matches.first?.iconPNG, data.count <= 128 * 1024 else { return nil }
        return data
    }

    static func expectedBundle(for selection: Selection, defaults: UserDefaults = .standard) -> String? {
        let entries = repositoryReceipts(from: defaults.data(forKey: receiptsKey) ?? Data(), repositories: [selection.repository])
        let matches = entries.filter { $0.matchesVariant(filename: selection.asset, tag: selection.tag) }
        return matches.count == 1 ? matches.first?.bundleIdentifier : nil
    }

}


// Release tags, bundle versions and filenames are not generally interchangeable.
// A numeric tag is only used as a version when the receipt permits comparison.
private struct NumericVersion: Comparable {
    private let components: [Int]

    init?(_ value: String, isReleaseTag: Bool) {
        let raw = isReleaseTag ? Self.stripVersionPrefix(value) : value
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        components = numbers + Array(repeating: 0, count: 4 - numbers.count)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }

    static func stripVersionPrefix(_ tag: String) -> String {
        tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag
    }
}

// Preserve all characters on either side of the version token. In particular,
// one platform or IPA variant must never inherit another variant's receipt.
private struct VersionedFilename: Equatable {
    let prefix: Substring
    let suffix: Substring

    init?(_ filename: String, tag: String) {
        let version = NumericVersion.stripVersionPrefix(tag)
        guard version.range(of: #"^[0-9]+(?:\.[0-9]+){1,3}$"#, options: .regularExpression) != nil else { return nil }
        let escapedVersion = NSRegularExpression.escapedPattern(for: version)
        let pattern = #"(?<![A-Za-z0-9])(?<![0-9]\.)(?:[vV])?"# + escapedVersion + #"(?![A-Za-z0-9]|\.[0-9])"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = expression.matches(in: filename, range: NSRange(filename.startIndex..., in: filename))
        guard matches.count == 1, let range = Range(matches[0].range, in: filename) else { return nil }
        prefix = filename[..<range.lowerBound]
        suffix = filename[range.upperBound...]
    }
}
