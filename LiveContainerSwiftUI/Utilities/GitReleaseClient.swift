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
        return try decode(data, response: http, repository: repository)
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
        return Release(tag_name: release.tag_name, draft: false, prerelease: false, assets: assets, published_at: release.published_at)
    }
}
