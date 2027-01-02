//
//  GitHubSourceManager.swift
//  LiveContainerSwiftUI
//
//  Adds GitHub repositories as Sources via the GitHub REST API.
//  A repo URL (https://github.com/owner/repo) is persisted exactly like an
//  AltSource URL; its releases' .ipa assets are mapped onto the native
//  AltStoreSource models. The mapped source is returned as AltSource-shaped
//  JSON so the existing on-disk cache and decoder keep working unchanged.
//

import Foundation

enum GitHubSourceManager {
    struct Repository: Equatable {
        let owner: String
        let repo: String
        var canonicalURL: URL { URL(string: "https://github.com/\(owner)/\(repo)")! }
    }

    /// Accepts github.com/owner/repo with optional scheme, trailing slash,
    /// ".git", "/releases" or "/releases/latest" suffixes.
    static func parse(_ rawValue: String) -> Repository? {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value),
              let host = url.host?.lowercased(),
              host == "github.com" || host == "www.github.com" else { return nil }
        var parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        let owner = parts[0]
        var repo = parts[1]
        if repo.hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !owner.isEmpty, !repo.isEmpty,
              owner.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              repo.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        // Extra path segments are only accepted for release pages.
        if parts.count > 2 {
            guard parts[2] == "releases" else { return nil }
        }
        parts = [owner, repo]
        return Repository(owner: owner, repo: repo)
    }

    static func isGitHubURL(_ url: URL) -> Bool {
        parse(url.absoluteString) != nil
    }

    static func canonicalURL(from rawValue: String) -> URL? {
        parse(rawValue)?.canonicalURL
    }

    // MARK: - GitHub REST API

    private struct GitHubRepo: Decodable {
        let name: String
        let fullName: String?
        let description: String?
        let htmlURL: String?
        let owner: Owner
        struct Owner: Decodable {
            let login: String
            let avatarURL: String?
            enum CodingKeys: String, CodingKey {
                case login
                case avatarURL = "avatar_url"
            }
        }

        enum CodingKeys: String, CodingKey {
            case name, description, owner
            case fullName = "full_name"
            case htmlURL = "html_url"
        }
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let name: String?
        let body: String?
        let publishedAt: String?
        let prerelease: Bool
        let draft: Bool?
        let assets: [GitHubAsset]
        enum CodingKeys: String, CodingKey {
            case name, body, prerelease, draft, assets
            case tagName = "tag_name"
            case publishedAt = "published_at"
        }
    }

    private struct GitHubAsset: Decodable {
        let name: String
        let browserDownloadURL: String
        let size: Int64
        enum CodingKeys: String, CodingKey {
            case name, size
            case browserDownloadURL = "browser_download_url"
        }
    }

    private static func apiRequest(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://api.github.com\(path)")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LiveContainer-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private static func fetch<T: Decodable>(_: T.Type, path: String) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: apiRequest(path))
        if let http = response as? HTTPURLResponse, !(200 ... 299).contains(http.statusCode) {
            let message = switch http.statusCode {
            case 403, 429:
                "GitHub API rate limit exceeded (60 requests/hour). Please try again later."
            case 404:
                "GitHub repository not found."
            default:
                "GitHub API error (HTTP \(http.statusCode))."
            }
            throw NSError(domain: "GitHubSource", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Fetches repo + releases and returns AltSource-shaped JSON data that
    /// AltStoreSourceLoader.decode can read (and the cache can store).
    static func loadSourceData(for repository: Repository) async throws -> Data {
        let repo: GitHubRepo = try await fetch(
            GitHubRepo.self, path: "/repos/\(repository.owner)/\(repository.repo)"
        )
        let releases: [GitHubRelease] = try await fetch(
            [GitHubRelease].self,
            path: "/repos/\(repository.owner)/\(repository.repo)/releases?per_page=100"
        )

        var versions: [[String: Any]] = []
        for release in releases where release.draft != true {
            let ipas = release.assets.filter { $0.name.lowercased().hasSuffix(".ipa") }
            for asset in ipas {
                var version: [String: Any] = [
                    "version": strippedVersion(release.tagName),
                    "downloadURL": asset.browserDownloadURL,
                    "size": asset.size,
                ]
                if ipas.count > 1 {
                    // Distinguish multiple IPAs in one release by file name.
                    version["buildNumber"] = asset.name
                }
                if let date = release.publishedAt { version["date"] = date }
                let notes = release.body ?? release.name ?? ""
                if !notes.isEmpty { version["localizedDescription"] = notes }
                versions.append(version)
            }
        }
        guard !versions.isEmpty else {
            throw NSError(domain: "GitHubSource", code: 404,
                          userInfo: [NSLocalizedDescriptionKey:
                              "No .ipa releases found in \(repository.owner)/\(repository.repo)."])
        }

        let bundleID = "com.github.\(sanitized(repository.owner)).\(sanitized(repository.repo))"
        var app: [String: Any] = [
            "name": repo.name,
            "bundleIdentifier": bundleID,
            "developerName": repo.owner.login,
            "versions": versions,
            "beta": releases.first(where: { $0.draft != true })?.prerelease ?? false,
        ]
        if let description = repo.description { app["localizedDescription"] = description }
        if let avatar = repo.owner.avatarURL { app["iconURL"] = avatar }

        var source: [String: Any] = [
            "name": repo.fullName ?? "\(repository.owner)/\(repository.repo)",
            "identifier": bundleID,
            "apps": [app],
        ]
        if let description = repo.description { source["description"] = description }
        if let avatar = repo.owner.avatarURL { source["iconURL"] = avatar }
        if let html = repo.htmlURL { source["website"] = html }
        return try JSONSerialization.data(withJSONObject: source)
    }

    private static func strippedVersion(_ tag: String) -> String {
        var value = tag.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("v") || value.hasPrefix("V") { value = String(value.dropFirst()) }
        return value.isEmpty ? tag : value
    }

    private static func sanitized(_ component: String) -> String {
        component.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "-" }
            .reduce(into: "") { $0.append($1) }
    }
}
