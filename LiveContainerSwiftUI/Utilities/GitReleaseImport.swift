import Foundation

enum GitReleaseImport {
    enum LookupError: Error {
        case invalidRepository, notFound, rateLimited, unauthorized, unavailable, noIPA
    }

    enum Provider: String {
        case github = "github.com"
        case gitlab = "gitlab.com"

        var name: String { self == .github ? "GitHub" : "GitLab" }
        var tokenPrefix: String { self == .github ? "github_pat_" : "glpat-" }
        var createTokenURL: URL {
            switch self {
            case .github: URL(string: "https://github.com/settings/personal-access-tokens/new")!
            case .gitlab: URL(string: "https://gitlab.com/-/user_settings/personal_access_tokens")!
            }
        }
    }

    struct Repository {
        let provider: Provider
        let owner: String
        let name: String

        init(_ input: String) throws {
            guard let parts = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
                  parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
                  let provider = Provider(rawValue: host),
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.query == nil, parts.fragment == nil else {
                throw LookupError.invalidRepository
            }
            var path = Array(parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false))
            if path.last == "" { path.removeLast() }
            guard path.count >= 3, path.removeFirst().isEmpty else { throw LookupError.invalidRepository }
            if provider == .github, path.count == 3, path.last == "releases" { path.removeLast() }
            if provider == .gitlab, path.suffix(2) == ["-", "releases"] { path.removeLast(2) }
            guard (2...12).contains(path.count),
                  !(provider == .gitlab && path.prefix(3).elementsEqual(["api", "v4", "projects"])),
                  provider != .github || path.count == 2 else { throw LookupError.invalidRepository }
            var name = String(path.removeLast())
            if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
            let valid = path.allSatisfy {
                $0.range(of: provider == .github ? #"^[A-Za-z0-9][A-Za-z0-9-]*$"# : #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#,
                         options: .regularExpression) != nil
            }
            guard valid, name.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
                  name != ".", name != ".." else { throw LookupError.invalidRepository }
            self.provider = provider
            self.owner = path.joined(separator: "/")
            self.name = name
        }

        var slug: String { "\(owner)/\(name)" }

        func displayName(publishedName: String?) -> String {
            let title = publishedName ?? name
            // Keep the developer’s casing; strip a trailing platform qualifier.
            let clean = title.replacingOccurrences(of: #"[-_. ]+iOS$"#, with: "",
                                                   options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? title : clean
        }

        var sourceURL: URL { URL(string: "https://\(provider.rawValue)/\(slug.lowercased())")! }

        var gitLabProjectEndpoint: URL {
            let encodedPath = slug.lowercased().replacingOccurrences(of: "/", with: "%2F")
            return URL(string: "https://gitlab.com/api/v4/projects/\(encodedPath)")!
        }

        var request: URLRequest {
            if provider == .gitlab {
                return URLRequest(url: URL(string: gitLabProjectEndpoint.absoluteString + "/releases/permalink/latest")!,
                                  timeoutInterval: 30)
            }
            // Both path components are validated before this URL is constructed.
            let url = URL(string: "https://api.github.com/repos/\(slug)/releases/latest")!
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            return request
        }
    }

    enum InstallTarget {
        case repository(Repository), manifest, direct, invalidGitAttachment
    }

    static func installTarget(for address: String) -> InstallTarget {
        if DirectAsset(address) != nil { return .direct }
        // Never let malformed GitLab attachment URLs fall through to ordinary
        // unverified direct installation or be misread as a nested repository.
        if GitLabAttachment.looksLikeAttachment(address) { return .invalidGitAttachment }
        if let repository = try? Repository(address) { return .repository(repository) }
        if URLComponents(string: address)?.scheme?.lowercased() == "itms-services" { return .manifest }
        return .direct
    }

    /// GitLab has three project attachment URL forms. The path identifies a
    /// candidate project only; the public release must publish this exact URL.
    struct GitLabAttachment {
        let repository: Repository?
        let projectID: Int?

        init?(path: [String]) {
            guard path.count >= 5, path[path.count - 3] == "uploads",
                  path[path.count - 2].range(of: #"^[0-9a-fA-F]{32}$"#, options: .regularExpression) != nil else { return nil }
            var prefix = Array(path.dropLast(3))
            if prefix.count == 3, prefix.prefix(2).elementsEqual(["-", "project"]) {
                guard let id = Int(prefix[2]), id > 0, String(id) == prefix[2] else { return nil }
                projectID = id
                repository = nil
                return
            }
            if prefix.last == "-" { prefix.removeLast() }
            let slug = prefix.joined(separator: "/")
            guard let parsed = try? Repository("https://gitlab.com/" + slug),
                  parsed.slug == slug else { return nil }
            repository = parsed
            projectID = nil
        }

        func belongs(to project: GitLabProject) -> Bool {
            if let projectID { return projectID == project.id }
            return repository?.slug.lowercased() == project.path_with_namespace.lowercased()
        }

        static func looksLikeAttachment(_ address: String) -> Bool {
            guard let parts = URLComponents(string: address), parts.host?.lowercased() == "gitlab.com",
                  parts.url?.pathExtension.lowercased() == "ipa" else { return false }
            let path = parts.percentEncodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
            guard let marker = path.firstIndex(of: "uploads"), marker >= 2 else { return false }
            if let separator = path.firstIndex(of: "-") {
                return (separator >= 2 && marker == separator + 1)
                    || (separator == 0 && marker == 3 && path.dropFirst().first == "project")
            }
            return marker == path.count - 3
        }
    }

    struct DirectAsset {
        let repository: Repository?
        let projectID: Int?
        let provider: Provider
        let url: URL
        let tag: String?
        var filename: String { url.lastPathComponent }

        func asset(in release: Release, verifiedRepository: Repository? = nil) -> Asset? {
            // Exact published URL or an explicitly recognized latest alias only.
            if let exact = release.assets.first(where: {
                $0.browser_download_url == url || $0.originalURL == url
            }) { return exact }
            guard let repository,
                  let canonical = verifiedRepository ?? Optional(repository),
                  (release.repositoryURL.flatMap { try? Repository($0) }?.sourceURL ?? canonical.sourceURL) == canonical.sourceURL else { return nil }
            let matches: [Asset]
            if provider == .github, tag == nil || tag == release.tag_name {
                matches = release.assets.filter { asset in
                    asset.name == filename && asset.browser_download_url.path.lowercased().hasPrefix("/" + canonical.slug.lowercased() + "/releases/download/")
                }
            } else if provider == .gitlab, tag == nil,
                      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                      let path = Self.decodedPath(parts),
                      let marker = path.firstIndex(of: "-"),
                      Array(path.dropFirst(marker + 1).prefix(4)) == ["releases", "permalink", "latest", "downloads"] {
                let suffix = Array(path.dropFirst(marker + 5))
                matches = release.assets.filter { asset in
                    guard let parts = URLComponents(url: asset.browser_download_url, resolvingAgainstBaseURL: false),
                          let assetPath = Self.decodedPath(parts),
                          let index = assetPath.firstIndex(of: "-"),
                          Array(assetPath.dropFirst(index + 1).prefix(3)) == ["releases", release.tag_name, "downloads"] else { return false }
                    return Array(assetPath.dropFirst(index + 4)) == suffix
                }
            } else { return nil }
            return matches.count == 1 ? matches[0] : nil
        }

        init?(_ address: String) {
            guard var parts = URLComponents(string: address), let inputURL = parts.url,
                  parts.scheme?.lowercased() == "https",
                  let host = parts.host?.lowercased(), let provider = Provider(rawValue: host),
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.fragment == nil, inputURL.pathExtension.lowercased() == "ipa",
                  parts.percentEncodedPath.hasPrefix("/") else { return nil }

            // Pasted tracking/query parameters never accompany the canonical
            // public asset download. They cannot bypass verification.
            parts.query = nil
            guard let url = parts.url else { return nil }
            self.provider = provider
            self.url = url
            // GitLab generic packages use a numeric project ID or a single
            // percent-encoded namespace segment. Resolve identity via the API.
            if provider == .gitlab {
                let raw = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                if raw.count == 9, raw.prefix(3).elementsEqual(["api", "v4", "projects"]),
                   raw[4...5].elementsEqual(["packages", "generic"]),
                   let identity = raw[3].removingPercentEncoding,
                   let packagePath = Self.decodedPath(URLComponents(string: "https://gitlab.com/" + raw[6...].joined(separator: "/"))!),
                   packagePath.count == 3 {
                    let numeric = Int(identity)
                    let parsed = try? Repository("https://gitlab.com/" + identity)
                    guard (numeric.map { $0 > 0 && String($0) == identity } == true) || parsed != nil else { return nil }
                    repository = parsed
                    projectID = numeric
                    tag = packagePath[1]
                    return
                }
            }
            guard let path = Self.decodedPath(parts) else { return nil }
            if provider == .gitlab, let attachment = GitLabAttachment(path: path) {
                repository = attachment.repository
                projectID = attachment.projectID
                tag = nil
                return
            }
            guard let location = Self.location(in: path, provider: provider),
                  let repository = try? Repository("https://\(host)/\(location.project.joined(separator: "/"))") else { return nil }
            self.repository = repository
            self.projectID = nil
            self.tag = location.tag
        }

        private typealias Location = (project: ArraySlice<String>, tag: String?)

        static func decodedPath(_ parts: URLComponents) -> [String]? {
            // Decode one segment at a time. Encoded slashes cannot change the
            // repository boundary, and decoded percent signs cannot be decoded again.
            let raw = parts.percentEncodedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            let path = raw.compactMap { $0.removingPercentEncoding }
            guard path.count == raw.count, path.allSatisfy({
                !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\")
                    && !$0.contains("%") && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            }) else { return nil }
            return path
        }

        private static func location(in path: [String], provider: Provider) -> Location? {
            switch provider {
            case .github: return githubLocation(in: path)
            case .gitlab: return gitLabLocation(in: path)
            }
        }

        private static func githubLocation(in path: [String]) -> Location? {
            guard path.count == 6, path[2] == "releases" else { return nil }
            let project = path.prefix(2)
            if path[3] == "download" { return (project, path[4]) }
            if path[3...4].elementsEqual(["latest", "download"]) { return (project, nil) }
            return nil
        }

        private static func gitLabLocation(in path: [String]) -> Location? {
            // The /-/ separator distinguishes a GitLab project from nested groups.
            guard let marker = path.firstIndex(of: "-"), marker >= 2 else { return nil }
            let project = path.prefix(upTo: marker)
            let assetPath = Array(path.dropFirst(marker + 1))
            guard assetPath.count >= 3 else { return nil }
            switch assetPath[0] {
            case "releases":
                if assetPath.count >= 5, assetPath[1...3].elementsEqual(["permalink", "latest", "downloads"]) {
                    return (project, nil)
                }
                if assetPath.count >= 4, assetPath[2] == "downloads" {
                    return (project, assetPath[1])
                }
                return nil
            case "package_files":
                return (project, nil)
            default:
                return nil
            }
        }
    }

    struct Asset: Decodable, Hashable {
        let name: String
        let state: String
        let browser_download_url: URL
        let digest: String?
        let originalURL: URL?
        let checksumURL: URL?
        let iconURL: URL?

        init(name: String, state: String, browser_download_url: URL, digest: String? = nil, originalURL: URL? = nil, checksumURL: URL? = nil, iconURL: URL? = nil) {
            self.name = name
            self.state = state
            self.browser_download_url = browser_download_url
            self.digest = digest
            self.originalURL = originalURL
            self.checksumURL = checksumURL
            self.iconURL = iconURL
        }

        var integrity: Integrity { Integrity(publishedDigest: digest) }
    }

    struct Release: Decodable, Hashable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        let published_at: Date?
        var repositoryURL: String? = nil
        var iconURL: URL? = nil
    }
}
