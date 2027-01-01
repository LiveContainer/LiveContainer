import Foundation

extension GitReleaseImport {
    struct Presentation: Hashable {
        let repositoryName: String?
        let summary: String?
        let icon: URL?
        let publisher: String?

        func preservingMissingFields(from previous: Presentation?) -> Presentation {
            Presentation(repositoryName: repositoryName ?? previous?.repositoryName,
                         summary: summary ?? previous?.summary,
                         icon: icon ?? previous?.icon,
                         publisher: publisher ?? previous?.publisher)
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
    }

    private struct GitLabFile: Decodable {
        let name: String
        let type: String
    }

    // Metadata is optional and never blocks loading the release or changing sources.
    static func loadPresentation(_ repository: Repository, session: URLSession = GitProviderAPI.session) async -> Presentation {
        if repository.provider == .gitlab {
            guard let project = try? await loadGitLabProject(repository, session: session, allowCached: true) else {
                return Presentation(repositoryName: nil, summary: nil, icon: nil, publisher: nil)
            }
            let avatar = project.avatar_url.flatMap {
                $0.scheme == "https" && $0.host == "gitlab.com" && $0.user == nil && $0.password == nil && $0.port == nil
                ? $0 : nil
            }
            let summary = sourceSummary(project.description)
            async let readmeSummary = summary == nil ? gitLabReadmeSummary(project.id, session: session) : nil
            async let repositoryIcon = avatar == nil ? gitLabIcon(project.id, session: session) : nil
            let (fallbackSummary, fallbackIcon) = await (readmeSummary, repositoryIcon)
            return Presentation(repositoryName: project.name, summary: summary ?? fallbackSummary,
                                icon: avatar ?? fallbackIcon, publisher: project.namespace?.name ?? repository.owner)
        }
        let api = URL(string: "https://api.github.com/repos/\(repository.slug)")!
        async let details = metadata(RepositoryDetails.self, from: api, session: session)
        async let files = metadata([RepositoryFile].self, from: api.appendingPathComponent("contents/app"), session: session)
        let (repo, entries) = await (details, files)
        let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png", "icon.png"]
        let canonical = repo?.full_name.flatMap { try? Repository("https://github.com/" + $0) } ?? repository
        let prefix = "/\(canonical.slug.lowercased())/"
        let appIcon = names.lazy.compactMap { name in
            entries?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.download_url
        }.first { url in
            url.scheme == "https" && url.host == "raw.githubusercontent.com"
                && url.path.lowercased().hasPrefix(prefix)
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
                            icon: appIcon ?? avatar, publisher: repo?.owner.login)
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

    private static func gitLabTree(_ projectID: Int, directory: String, session: URLSession) async -> [GitLabFile] {
        var url = URLComponents(string: "https://gitlab.com/api/v4/projects/\(projectID)/repository/tree")!
        url.queryItems = [.init(name: "ref", value: "HEAD"), .init(name: "path", value: directory), .init(name: "per_page", value: "100")]
        guard let endpoint = url.url, let data = await publicData(endpoint, maxBytes: 64 * 1024, session: session),
              let files = try? JSONDecoder().decode([GitLabFile].self, from: data) else { return [] }
        return files.filter { $0.type == "blob" }
    }

    private static func gitLabIcon(_ projectID: Int, session: URLSession) async -> URL? {
        let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png", "icon.png"]
        for directory in ["app", ""] {
            let files = await gitLabTree(projectID, directory: directory, session: session)
            if let name = names.lazy.compactMap({ preferred in
                files.first { $0.name.caseInsensitiveCompare(preferred) == .orderedSame }?.name
            }).first {
                let path = directory.isEmpty ? name : "\(directory)/\(name)"
                return gitLabRawFileURL(projectID, path: path)
            }
        }
        return nil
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
