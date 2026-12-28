import Foundation

enum GitProviderAPI {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    typealias Provider = GitReleaseImport.Provider

    static func isAPI(_ url: URL?, provider: Provider = .github) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.port == nil, url.user == nil, url.password == nil else { return false }
        switch provider {
        case .github: return url.host?.lowercased() == "api.github.com"
        case .gitlab:
            // GitLab hosts its downloads on the API domain too. Attach credentials
            // only to project metadata and release lookups, never the package registry.
            guard url.host?.lowercased() == "gitlab.com",
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
            let path = parts.percentEncodedPath.split(separator: "/")
            guard path.starts(with: ["api", "v4", "projects"]) else { return false }
            return path.count == 4
                || (path.count == 6 && path[4] == "releases")
                || (path.count == 7 && path.suffix(3).elementsEqual(["releases", "permalink", "latest"]))
        }
    }

    static func authorized(_ request: URLRequest, token: String?, provider: Provider = .github) -> URLRequest {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        request.setValue(nil, forHTTPHeaderField: "PRIVATE-TOKEN")
        if isAPI(request.url, provider: provider),
           let token = token.flatMap({ GitTokenStore.normalized($0, provider: provider) }) {
            switch provider {
            case .github: request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            case .gitlab: request.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
            }
        }
        return request
    }

    static func data(for request: URLRequest, session: URLSession, provider: Provider = .github) async throws -> (Data, URLResponse) {
        guard isAPI(request.url, provider: provider) else { throw GitReleaseImport.LookupError.unavailable }
        let secured = authorized(request, token: GitTokenStore.read(provider: provider), provider: provider)
        return try await session.data(for: secured, delegate: APIRedirectGuard(provider: provider))
    }

    final class APIRedirectGuard: NSObject, URLSessionTaskDelegate {
        let provider: Provider
        init(provider: Provider) { self.provider = provider }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(GitProviderAPI.isAPI(request.url, provider: provider) ? request : nil)
        }
    }
}
