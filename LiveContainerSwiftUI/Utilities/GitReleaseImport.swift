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
        case repository(Repository), manifest, direct
    }

    static func installTarget(for address: String) -> InstallTarget {
        if let repository = try? Repository(address) { return .repository(repository) }
        if URLComponents(string: address)?.scheme?.lowercased() == "itms-services" { return .manifest }
        return .direct
    }

    struct DirectAsset {
        let repository: Repository
        let url: URL
        let tag: String?
        var filename: String { url.lastPathComponent }

        func asset(in release: Release) -> Asset? {
            // Exact release metadata only; never apply another file's digest.
            release.assets.first { $0.browser_download_url == url }
        }

        init?(_ address: String) {
            guard let parts = URLComponents(string: address), let url = parts.url,
                  parts.scheme?.lowercased() == "https",
                  let host = parts.host?.lowercased(), let provider = Provider(rawValue: host),
                  parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.fragment == nil, url.pathExtension.lowercased() == "ipa",
                  parts.percentEncodedPath.hasPrefix("/") else { return nil }

            guard let path = Self.decodedPath(parts),
                  let location = Self.location(in: path, provider: provider),
                  let repository = try? Repository("https://\(host)/\(location.project.joined(separator: "/"))") else { return nil }
            self.repository = repository
            self.url = url
            self.tag = location.tag
        }

        private typealias Location = (project: ArraySlice<String>, tag: String?)

        private static func decodedPath(_ parts: URLComponents) -> [String]? {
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
            case "uploads", "package_files":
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

        init(name: String, state: String, browser_download_url: URL, digest: String? = nil) {
            self.name = name
            self.state = state
            self.browser_download_url = browser_download_url
            self.digest = digest
        }

        var integrity: Integrity { Integrity(publishedDigest: digest) }
    }

    struct Release: Decodable, Hashable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
        let published_at: Date?
    }
}
