import Foundation

extension GitReleaseImport {
    struct Presentation: Hashable {
        let repositoryName: String?
        let summary: String?
        let icon: URL?
        let publisher: String?
        var publisherIcon: URL? = nil

        /// A source may use publisher/repository avatar; an app card may not.
        var sourceIcon: URL? { icon ?? publisherIcon }

        func preservingMissingFields(from previous: Presentation?) -> Presentation {
            Presentation(repositoryName: repositoryName ?? previous?.repositoryName,
                         summary: summary ?? previous?.summary,
                         icon: icon ?? previous?.icon,
                         publisher: publisher ?? previous?.publisher,
                         publisherIcon: publisherIcon ?? previous?.publisherIcon)
        }

        var isComplete: Bool { repositoryName != nil && summary != nil && icon != nil && publisher != nil }
    }

    private struct RepositoryDetails: Decodable {
        struct Owner: Decodable {
            let login: String
            let avatar_url: URL?
        }
        let name: String
        let description: String?
        let default_branch: String?
        let full_name: String?
        let owner: Owner
    }

    private struct RepositoryFile: Decodable {
        let name: String
        let download_url: URL?
        let type: String?
    }

    private struct GitLabFile: Decodable {
        let name: String?
        let type: String
        let path: String?
    }

    private struct GitHubTree: Decodable { let tree: [GitLabFile] }

    // Metadata is optional and never blocks loading the release or changing sources.
    static func loadPresentation(_ repository: Repository, session: URLSession = GitProviderAPI.session) async -> Presentation {
        if repository.provider == .gitlab {
            guard let project = try? await loadGitLabProject(repository, session: session, allowCached: true) else {
                return Presentation(repositoryName: nil, summary: nil, icon: nil, publisher: nil)
            }
            let avatar = project.avatar_url.flatMap { value -> URL? in
                let resolved = value.scheme == nil
                    ? URL(string: value.relativeString, relativeTo: URL(string: "https://gitlab.com"))?.absoluteURL : value
                guard let url = resolved, url.scheme == "https", url.host == "gitlab.com",
                      url.user == nil, url.password == nil, url.port == nil,
                      url.path.hasPrefix("/uploads/-/system/project/avatar/" + String(project.id) + "/") else { return nil }
                return url
            }
            let summary = sourceSummary(project.description)
            async let readmeSummary = summary == nil ? gitLabReadmeSummary(project.id, session: session) : nil
            async let repositoryIcon = gitLabIcon(project.id, session: session)
            let (fallbackSummary, fallbackIcon) = await (readmeSummary, repositoryIcon)
            return Presentation(repositoryName: project.name, summary: summary ?? fallbackSummary,
                                icon: fallbackIcon, publisher: project.namespace?.name ?? repository.owner, publisherIcon: avatar)
        }
        let api = URL(string: "https://api.github.com/repos/\(repository.slug)")!
        async let details = metadata(RepositoryDetails.self, from: api, session: session)
        async let files = metadata([RepositoryFile].self, from: api.appendingPathComponent("contents/app"), session: session)
        let (repo, entries) = await (details, files)
        let names = conventionalIconNames
        let canonical = repo?.full_name.flatMap { try? Repository("https://github.com/" + $0) } ?? repository
        let prefix = "/\(canonical.slug.lowercased())/"
        func chooseIcon(_ files: [RepositoryFile]?) -> URL? {
            names.lazy.compactMap { name in
                files?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.type != "dir" })?.download_url
            }.first { url in
                url.scheme == "https" && url.host == "raw.githubusercontent.com"
                    && url.user == nil && url.password == nil && url.port == nil
                    && url.path.lowercased().hasPrefix(prefix)
            }
        }
        var appIcon = chooseIcon(entries)
        if appIcon == nil, let branch = repo?.default_branch,
           let encoded = branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))),
           let treeURL = URL(string: "https://api.github.com/repos/" + canonical.slug + "/git/trees/" + encoded + "?recursive=1"),
           let tree = await metadata(GitHubTree.self, from: treeURL, session: session),
           let path = conventionalIconPath(tree.tree.compactMap { $0.type == "blob" ? $0.path : nil }),
           let encodedPath = encodedRepositoryPath(path) {
            appIcon = URL(string: "https://raw.githubusercontent.com/" + canonical.slug + "/" + encoded + "/" + encodedPath)
        }
        let avatar = repo?.owner.avatar_url.flatMap { url in
            url.scheme == "https" && url.host == "avatars.githubusercontent.com" ? url : nil
        }
        let summary = sourceSummary(repo?.description)
        var fallback: String?
        if summary == nil, let branch = repo?.default_branch,
           let encoded = branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) {
            for name in ["README.md", "README", "readme.md"] {
                guard let url = URL(string: "https://raw.githubusercontent.com/" + canonical.slug + "/" + encoded + "/" + name),
                      let data = await publicData(url, provider: .github, maxBytes: 16 * 1024, session: session) else { continue }
                if let parsed = readmeSummary(String(decoding: data, as: UTF8.self)) { fallback = parsed; break }
            }
        }
        return Presentation(repositoryName: repo?.name, summary: summary ?? fallback,
                            icon: appIcon, publisher: repo?.owner.login, publisherIcon: avatar)
    }

    // Public same-project metadata only: never attach a saved provider token to
    // repository file requests, and reject redirects rather than follow links in a README.
    private final class PublicMetadataRedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static func publicData(_ url: URL, provider: Provider = .gitlab, maxBytes: Int, session: URLSession) async -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(nil, forHTTPHeaderField: "PRIVATE-TOKEN")
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        if session === GitProviderAPI.session, provider == .gitlab {
            do { try await GitProviderAPI.cooldowns.check(provider, authenticated: false) } catch { return nil }
        }
        request.setValue("bytes=0-\(maxBytes - 1)", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await session.bytes(for: request, delegate: PublicMetadataRedirectGuard()) else { return nil }
        if session === GitProviderAPI.session, provider == .gitlab {
            await GitProviderAPI.cooldowns.observe(response, provider: provider, authenticated: false)
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode, [200, 206].contains(status) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < maxBytes else { break }
                data.append(byte)
            }
            return data
        } catch { return nil }
    }

    // These paths are generated from a verified public project ID and known file names.
    static func gitLabRawFileURL(_ projectID: Int, path: String) -> URL? {
        guard projectID > 0, let encoded = path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) else { return nil }
        return URL(string: "https://gitlab.com/api/v4/projects/\(projectID)/repository/files/\(encoded)/raw?ref=HEAD")
    }

    private static func gitLabTree(_ projectID: Int, directory: String, session: URLSession, recursive: Bool = false) async -> [GitLabFile] {
        var url = URLComponents(string: "https://gitlab.com/api/v4/projects/\(projectID)/repository/tree")!
        url.queryItems = [.init(name: "ref", value: "HEAD"), .init(name: "path", value: directory), .init(name: "per_page", value: "100")]
        if recursive { url.queryItems?.append(.init(name: "recursive", value: "true")) }
        guard let endpoint = url.url, let data = await publicData(endpoint, maxBytes: 64 * 1024, session: session),
              let files = try? JSONDecoder().decode([GitLabFile].self, from: data) else { return [] }
        return files.filter { $0.type == "blob" }
    }

    static func iconInitials(_ title: String) -> String {
        let words = title.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard let first = words.first else { return "?" }
        if words.count > 1 { return String((String(first.prefix(1)) + String(words[1].prefix(1))).uppercased().prefix(2)) }
        return String(first.uppercased().prefix(2))
    }

    static let conventionalIconNames = [
        "AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png",
        "app-icon.png", "app_icon.png", "icon.png", "AppIcon1024.png",
        "app-icon.jpg", "icon.jpg", "icon.jpeg", "icon.webp"
    ]

    static func publishedIcon(for filename: String?, among candidates: [URL]) -> URL? {
        let names: [String]
        if let filename {
            let stem = (filename as NSString).deletingPathExtension
            var variants: [String] = []
            for ext in ["png", "jpg", "jpeg", "webp"] {
                variants.append("\(stem).\(ext)")
                variants.append("\(stem).icon.\(ext)")
                variants.append("\(stem)-icon.\(ext)")
            }
            names = variants
        } else { names = conventionalIconNames }
        for name in names {
            let matches = Set(candidates.filter { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame })
            if matches.count == 1 { return matches.first }
            if matches.count > 1 { return nil }
        }
        return nil
    }

    static func encodedRepositoryPath(_ path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count <= 24, components.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("%")
                && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        }) else { return nil }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.~"))
        let encoded = components.compactMap { $0.addingPercentEncoding(withAllowedCharacters: safe) }
        return encoded.count == components.count ? encoded.joined(separator: "/") : nil
    }

    /// Prefer root/app artwork, then a unique conventional app icon in an
    /// app icon asset catalog. Never choose an arbitrary screenshot or logo.
    static func conventionalIconPath(_ paths: [String]) -> String? {
        let valid = paths.filter { encodedRepositoryPath($0) != nil }
        for directory in ["app/", ""] {
            for name in conventionalIconNames {
                let matches = valid.filter { $0.caseInsensitiveCompare(directory + name) == .orderedSame }
                if matches.count == 1 { return matches.first }
            }
        }
        let catalogs = valid.filter { path in
            path.split(separator: "/").dropLast().contains { $0.caseInsensitiveCompare("AppIcon.appiconset") == .orderedSame }
        }
        for name in conventionalIconNames {
            let matches = catalogs.filter { ($0 as NSString).lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }
            if matches.count == 1 { return matches.first }
            if matches.count > 1 { return nil }
        }
        return nil
    }

    private static func gitLabIcon(_ projectID: Int, session: URLSession) async -> URL? {
        let names = conventionalIconNames
        for directory in ["app", ""] {
            let files = await gitLabTree(projectID, directory: directory, session: session)
            if let name = names.lazy.compactMap({ preferred in
                files.first { $0.name?.caseInsensitiveCompare(preferred) == .orderedSame }?.name
            }).first {
                let path = directory.isEmpty ? name : "\(directory)/\(name)"
                return gitLabRawFileURL(projectID, path: path)
            }
        }
        let recursive = await gitLabTree(projectID, directory: "", session: session, recursive: true)
        guard let path = conventionalIconPath(recursive.compactMap(\.path)) else { return nil }
        return gitLabRawFileURL(projectID, path: path)
    }

    private static func gitLabReadmeSummary(_ projectID: Int, session: URLSession) async -> String? {
        guard let url = gitLabRawFileURL(projectID, path: "README.md"),
              let text = await publicData(url, maxBytes: 16 * 1024, session: session) else { return nil }
        return readmeSummary(String(decoding: text, as: UTF8.self))
    }

    // Take the first prose paragraph, not badges, screenshots, headings or install
    // instructions. Only plain text is returned; no Markdown/HTML is rendered.
    static func readmeSummary(_ readme: String) -> String? {
        var paragraph: [String] = []
        var inFence = false
        for raw in readme.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if inFence { continue }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("<") || line.hasPrefix("![")
                || line.hasPrefix("[![") || line.hasPrefix("-") || line.hasPrefix("|") || line.hasPrefix(">") {
                if !paragraph.isEmpty { break }
                continue
            }
            let plain = line.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            guard plain.rangeOfCharacter(from: .letters) != nil else { continue }
            paragraph.append(plain)
        }
        guard let summary = sourceSummary(paragraph.joined(separator: " ")) else { return nil }
        guard summary.count > 200 else { return summary }
        let prefix = summary.prefix(197)
        return (prefix.lastIndex(of: " ").map { String(prefix[..<$0]) } ?? String(prefix)) + "…"
    }

    static func sourceSummary(_ description: String?) -> String? {
        guard let description else { return nil }
        let summary = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return summary.isEmpty ? nil : summary
    }

    private static func metadata<T: Decodable>(_ type: T.Type, from url: URL, session: URLSession) async -> T? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await GitProviderAPI.data(for: request, session: session),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
