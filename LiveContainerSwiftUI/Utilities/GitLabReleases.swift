import Foundation

extension GitReleaseImport {
    struct GitLabProject: Decodable {
        struct Namespace: Decodable { let name: String }
        let id: Int
        let name: String
        let path_with_namespace: String
        let visibility: String
        let description: String?
        let avatar_url: URL?
        let namespace: Namespace?
    }

    private struct GitLabRelease: Decodable {
        struct Assets: Decodable {
            struct Link: Decodable {
                let url: URL
                let direct_asset_url: URL?
            }
            let links: [Link]
        }
        let tag_name: String
        let released_at: String
        let upcoming_release: Bool?
        let assets: Assets
    }

    static func loadGitLabProject(_ repository: Repository, session: URLSession = GitProviderAPI.session, allowCached: Bool = false) async throws -> GitLabProject {
        guard repository.provider == .gitlab else { throw LookupError.invalidRepository }
        return try await loadGitLabProject(endpoint: repository.gitLabProjectEndpoint, expectedSlug: repository.slug, expectedID: nil, session: session, allowCached: allowCached)
    }

    static func loadGitLabProject(id: Int, session: URLSession) async throws -> GitLabProject {
        guard id > 0 else { throw LookupError.invalidRepository }
        let endpoint = URL(string: "https://gitlab.com/api/v4/projects/\(id)")!
        return try await loadGitLabProject(endpoint: endpoint, expectedSlug: nil, expectedID: id, session: session, allowCached: false)
    }

    private actor GitLabProjectCache {
        struct Entry { let project: GitLabProject; let expires: Date }
        var entries: [URL: Entry] = [:]
        func get(_ key: URL) -> GitLabProject? {
            guard let entry = entries[key], entry.expires > Date() else { entries.removeValue(forKey: key); return nil }
            return entry.project
        }
        func put(_ project: GitLabProject, key: URL) {
            if entries.count >= 128 { entries = entries.filter { $0.value.expires > Date() }; if entries.count >= 128 { entries.removeAll() } }
            entries[key] = Entry(project: project, expires: Date().addingTimeInterval(300))
        }
    }

    private static let gitLabProjectCache = GitLabProjectCache()

    private static func loadGitLabProject(endpoint: URL, expectedSlug: String?, expectedID: Int?, session: URLSession, allowCached: Bool) async throws -> GitLabProject {
        if allowCached, session === GitProviderAPI.session, let cached = await gitLabProjectCache.get(endpoint) { return cached }
        let request = URLRequest(url: endpoint, timeoutInterval: 15)
        let (data, response) = try await GitProviderAPI.data(for: request, session: session, provider: .gitlab)
        try checkResponse(response)
        guard let project = try? JSONDecoder().decode(GitLabProject.self, from: data),
              project.visibility == "public", project.id > 0,
              expectedSlug.map({ project.path_with_namespace.lowercased() == $0.lowercased() }) ?? true,
              expectedID.map({ project.id == $0 }) ?? true,
              (try? Repository("https://gitlab.com/" + project.path_with_namespace)) != nil else {
            throw LookupError.notFound
        }
        if session === GitProviderAPI.session { await gitLabProjectCache.put(project, key: endpoint) }
        return project
    }

    static func decodeGitLab(_ data: Data, project: GitLabProject) throws -> Release {
        guard project.visibility == "public", project.id > 0,
              let release = try? JSONDecoder().decode(GitLabRelease.self, from: data),
              release.upcoming_release != true else { throw LookupError.notFound }
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let published = clock.date(from: release.released_at) ?? ISO8601DateFormatter().date(from: release.released_at)
        guard let published, published <= Date() else { throw LookupError.notFound }

        let imageURLs = release.assets.links.map(\.url).filter {
            ["png", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased()) && isGitLabAssetURL($0, project: project)
        }
        var found = Set<String>()
        let assets = release.assets.links.compactMap { link -> Asset? in
            // Check the underlying link as well as the direct-release alias. Neither
            // may take an IPA download to a different project or host.
            let base = link.url
            guard isGitLabAssetURL(base, project: project) else { return nil }
            let isAttachment = URLComponents(url: base, resolvingAgainstBaseURL: false)
                .flatMap(DirectAsset.decodedPath).flatMap(GitLabAttachment.init(path:)) != nil
            let url = link.direct_asset_url.flatMap { alias -> URL? in
                guard isGitLabAssetURL(alias, project: project), alias.pathExtension.lowercased() == "ipa" else { return nil }
                if isAttachment, alias != base {
                    // For attachment links prefer only a same-project, exact
                    // tagged release alias for that same filename.
                    guard let parts = URLComponents(url: alias, resolvingAgainstBaseURL: false),
                          let path = DirectAsset.decodedPath(parts),
                          let marker = path.firstIndex(of: "-"),
                          Array(path.dropFirst(marker + 1).prefix(3)) == ["releases", release.tag_name, "downloads"],
                          alias.lastPathComponent == base.lastPathComponent else { return nil }
                }
                return alias
            } ?? base
            let filename = url.lastPathComponent
            guard url.pathExtension.lowercased() == "ipa", found.insert(filename).inserted else { return nil }
            let companions = release.assets.links.filter {
                isGitLabAssetURL($0.url, project: project)
                    && $0.url.lastPathComponent == base.lastPathComponent + ".sha256"
                    && $0.url.deletingLastPathComponent() == base.deletingLastPathComponent()
            }
            // Companion must be explicitly published as an exact sibling. Ambiguity fails closed.
            let invalidCompanion = companions.count > 1 ? "invalid" : nil
            return Asset(name: filename, state: "uploaded", browser_download_url: url,
                         digest: invalidCompanion, originalURL: base,
                         checksumURL: companions.count == 1 ? companions[0].url : nil,
                         iconURL: publishedIcon(for: filename, among: imageURLs))
        }
        guard !assets.isEmpty else { throw LookupError.noIPA }
        return Release(tag_name: release.tag_name, draft: false, prerelease: false, assets: assets, published_at: published, repositoryURL: "https://gitlab.com/" + project.path_with_namespace,
                       iconURL: publishedIcon(for: nil, among: imageURLs))
    }

    private static func isGitLabAssetURL(_ url: URL, project: GitLabProject) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "gitlab.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return false }

        // Split before decoding so an encoded project slug stays a single API segment.
        let segments = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        let decoded = segments.compactMap { $0.removingPercentEncoding?.lowercased() }
        guard decoded.count == segments.count,
              decoded.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("%") }) else {
            return false
        }
        if let path = DirectAsset.decodedPath(parts), let attachment = GitLabAttachment(path: path) {
            return attachment.belongs(to: project)
        }
        let slug = project.path_with_namespace.lowercased()
        if decoded.starts(with: ["api", "v4", "projects"]), decoded.count == 9 {
            return (decoded[3] == String(project.id) || decoded[3] == slug)
                && decoded[4...5].elementsEqual(["packages", "generic"])
                && decoded[6...].allSatisfy { !$0.contains("/") }
        }
        let namespace = slug.split(separator: "/").map(String.init)
        let rest = decoded.dropFirst(namespace.count)
        return decoded.starts(with: namespace) && rest.count >= 3
            && rest.first == "-" && ["releases", "package_files"].contains(rest.dropFirst().first ?? "")
            && rest.allSatisfy { !$0.contains("/") }
    }

}
