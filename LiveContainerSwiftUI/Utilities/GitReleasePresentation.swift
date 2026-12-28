import Foundation

extension GitReleaseImport {
    struct Presentation: Hashable {
        let repositoryName: String?
        let summary: String?
        let icon: URL?
        let publisher: String?
    }

    private struct RepositoryDetails: Decodable {
        struct Owner: Decodable {
            let login: String
            let avatar_url: URL?
        }
        let name: String
        let description: String?
        let owner: Owner
    }

    private struct RepositoryFile: Decodable {
        let name: String
        let download_url: URL?
    }

    // Metadata is optional and never blocks loading the release or changing sources.
    static func loadPresentation(_ repository: Repository, session: URLSession = GitProviderAPI.session) async -> Presentation {
        if repository.provider == .gitlab {
            guard let project = try? await loadGitLabProject(repository, session: session) else {
                return Presentation(repositoryName: nil, summary: nil, icon: nil, publisher: nil)
            }
            let avatar = project.avatar_url.flatMap {
                $0.scheme == "https" && $0.host == "gitlab.com" && $0.user == nil && $0.password == nil && $0.port == nil
                ? $0 : nil
            }
            return Presentation(repositoryName: project.name, summary: sourceSummary(project.description),
                                icon: avatar, publisher: project.namespace?.name ?? repository.owner)
        }
        let api = URL(string: "https://api.github.com/repos/\(repository.slug)")!
        async let details = metadata(RepositoryDetails.self, from: api, session: session)
        async let files = metadata([RepositoryFile].self, from: api.appendingPathComponent("contents/app"), session: session)
        let (repo, entries) = await (details, files)
        let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png", "icon.png"]
        let prefix = "/\(repository.slug.lowercased())/"
        let appIcon = names.lazy.compactMap { name in
            entries?.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.download_url
        }.first { url in
            url.scheme == "https" && url.host == "raw.githubusercontent.com"
                && url.path.lowercased().hasPrefix(prefix)
        }
        let avatar = repo?.owner.avatar_url.flatMap { url in
            url.scheme == "https" && url.host == "avatars.githubusercontent.com" ? url : nil
        }
        return Presentation(repositoryName: repo?.name, summary: sourceSummary(repo?.description),
                            icon: appIcon ?? avatar, publisher: repo?.owner.login)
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
