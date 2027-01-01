import Foundation

extension GitReleaseImport {
    static func load(_ repository: Repository, session: URLSession = GitProviderAPI.session, tag: String? = nil) async throws -> Release {
        let encodedTag = tag?.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~")))
        if repository.provider == .gitlab {
            let project = try await loadGitLabProject(repository, session: session)
            let url = URL(string: "https://gitlab.com/api/v4/projects/\(project.id)/releases/\(encodedTag ?? "permalink/latest")")!
            let (data, response) = try await GitProviderAPI.data(for: URLRequest(url: url, timeoutInterval: 30),
                                                            session: session, provider: .gitlab)
            try checkResponse(response)
            return try decodeGitLab(data, project: project)
        }
        var request = repository.request
        if let encodedTag {
            request.url = URL(string: "https://api.github.com/repos/\(repository.slug)/releases/tags/\(encodedTag)")!
        }
        let (data, response) = try await GitProviderAPI.data(for: request, session: session)
        guard let http = response as? HTTPURLResponse else { throw LookupError.unavailable }
        do {
            return try decode(data, response: http, repository: repository)
        } catch LookupError.noIPA {
            // GitHub returns /repositories/{id}/releases/... for a transferred repo.
            // The original slug lookup must independently resolve to that same ID.
            let segments = http.url?.pathComponents ?? []
            guard segments.count >= 5, segments[1] == "repositories", let id = Int(segments[2]) else {
                throw LookupError.noIPA
            }
            struct Identity: Decodable { let id: Int; let full_name: String; let `private`: Bool }
            let endpoint = URL(string: "https://api.github.com/repos/" + repository.slug)!
            let (identityData, identityResponse) = try await GitProviderAPI.data(for: URLRequest(url: endpoint), session: session)
            try checkResponse(identityResponse)
            let identity = try JSONDecoder().decode(Identity.self, from: identityData)
            guard identity.id == id, !identity.private,
                  let canonical = try? Repository("https://github.com/" + identity.full_name) else {
                throw LookupError.noIPA
            }
            return try decode(data, response: http, repository: canonical)
        }
    }

    struct DirectResolution {
        let repository: Repository
        let release: Release
        let asset: Asset
    }

    static func resolveDirect(_ direct: DirectAsset, session: URLSession = GitProviderAPI.session) async throws -> DirectResolution {
        let repository: Repository
        if let id = direct.projectID {
            let project = try await loadGitLabProject(id: id, session: session)
            repository = try Repository("https://gitlab.com/" + project.path_with_namespace)
        } else if let known = direct.repository {
            repository = known
        } else { throw LookupError.invalidRepository }

        let release: Release
        do {
            release = try await load(repository, session: session, tag: direct.tag)
        } catch LookupError.notFound where direct.provider == .gitlab && direct.tag != nil {
            // Generic package versions need not equal release tags, so try
            // latest metadata, but only accept the exact published URL.
            release = try await load(repository, session: session)
        }
        let canonical = release.repositoryURL.flatMap { try? Repository($0) } ?? repository
        guard let asset = direct.asset(in: release, verifiedRepository: canonical) else { throw LookupError.noIPA }
        return DirectResolution(repository: canonical, release: release, asset: asset)
    }

    static func lookupMessage(_ error: Error, provider: GitReleaseImport.Provider) -> String {
        switch error {
        case GitReleaseImport.LookupError.notFound: "No published release was found. Check that the repository is public."
        case GitReleaseImport.LookupError.noIPA: NSLocalizedString("lc.appList.github.noIPA", value: "No IPA files were found in this release.", comment: "")
        case GitReleaseImport.LookupError.rateLimited: "\(provider.name) rate limit reached. Try again later or add a token in Settings → Git Sources."
        case GitReleaseImport.LookupError.unauthorized: "\(provider.name) rejected the token. Replace or remove it in Settings → Git Sources."
        default: "Couldn’t load the release. Check your connection and try again."
        }
    }

    static func checkResponse(_ response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else { throw LookupError.unavailable }
        switch response.statusCode {
        case 200: break
        case 401: throw LookupError.unauthorized
        case 404: throw LookupError.notFound
        case 429: throw LookupError.rateLimited
        case 403 where response.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "RateLimit-Remaining") == "0"
                    || response.value(forHTTPHeaderField: "Retry-After") != nil:
            throw LookupError.rateLimited
        default: throw LookupError.unavailable
        }
    }

    static func decode(_ data: Data, response: HTTPURLResponse, repository: Repository) throws -> Release {
        try checkResponse(response)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let release = try? decoder.decode(Release.self, from: data),
              !release.draft, !release.prerelease else { throw LookupError.unavailable }
        let prefix = "/\(repository.slug.lowercased())/releases/download/"
        var filenames = Set<String>()
        let assets = release.assets.filter { asset in
            let url = asset.browser_download_url
            return asset.state == "uploaded"
                && asset.name.lowercased().hasSuffix(".ipa")
                && url.scheme?.lowercased() == "https"
                && url.host?.lowercased() == "github.com"
                && url.user == nil && url.password == nil && url.port == nil
                && url.query == nil && url.fragment == nil
                && url.path.lowercased().hasPrefix(prefix)
                && url.lastPathComponent == asset.name
                && filenames.insert(asset.name).inserted
        }
        guard !assets.isEmpty else { throw LookupError.noIPA }
        let imageURLs = release.assets.compactMap { asset -> URL? in
            let url = asset.browser_download_url
            guard asset.state == "uploaded", ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased()),
                  url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil,
                  url.port == nil, url.query == nil, url.fragment == nil,
                  url.path.lowercased().hasPrefix(prefix), url.lastPathComponent == asset.name,
                  url.pathComponents.dropFirst(5).dropLast().joined(separator: "/") == release.tag_name else { return nil }
            return url
        }
        return Release(tag_name: release.tag_name, draft: false, prerelease: false,
                       assets: assets.map { Asset(name: $0.name, state: $0.state, browser_download_url: $0.browser_download_url,
                                                 digest: $0.digest, iconURL: publishedIcon(for: $0.name, among: imageURLs)) },
                       published_at: release.published_at, repositoryURL: repository.sourceURL.absoluteString,
                       iconURL: publishedIcon(for: nil, among: imageURLs))
    }
}
