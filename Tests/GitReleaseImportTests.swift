import Foundation

@main
struct GitReleaseImportTests {
    static func main() async throws {
        typealias Lookup = GitReleaseImport
        let repo = try Lookup.Repository(" https://github.com/Example/Project.git/\n")
        precondition(repo.slug == "Example/Project")
        precondition(repo.request.url?.absoluteString == "https://api.github.com/repos/Example/Project/releases/latest")
        if case .repository = Lookup.installTarget(for: "https://github.com/Example/Project") {} else {
            fatalError("Install from URL did not recognize a GitHub repository")
        }
        if case .manifest = Lookup.installTarget(for: "itms-services://?action=download-manifest") {} else {
            fatalError("Existing manifest install changed")
        }
        for url in ["https://github.com/Example/Project/releases/download/v1/App.ipa",
                    "https://example.com/app.ipa", "file:///tmp/app.ipa"] {
            if case .direct = Lookup.installTarget(for: url) {} else {
                fatalError("Existing direct install changed: \(url)")
            }
        }
        let directOld = Lookup.DirectAsset("https://github.com/Droid-Deck/DroidDeck-iOS/releases/download/v0.3.21/DroidDeck.ipa")
        precondition(directOld?.repository?.slug == "Droid-Deck/DroidDeck-iOS" && directOld?.tag == "v0.3.21")
        let labDirect = Lookup.DirectAsset("https://gitlab.com/team/mobile/test/-/releases/v1.2/downloads/ios/Test.ipa")
        precondition(labDirect?.repository?.slug == "team/mobile/test" && labDirect?.tag == "v1.2")
        precondition(Lookup.DirectAsset("https://gitlab.com/team/test/-/uploads/0123456789abcdef0123456789abcdef/Test.ipa")?.repository?.slug == "team/test")
        let labLatest = Lookup.DirectAsset("https://gitlab.com/team/mobile/test/-/releases/permalink/latest/downloads/Test.ipa")
        precondition(labLatest?.repository?.slug == "team/mobile/test" && labLatest?.tag == nil)
        precondition(Lookup.DirectAsset("https://github.com/team/test/releases/latest/download/Test.ipa") != nil)
        for url in ["https://github.com.example/team/test/releases/download/v1/Test.ipa",
                    "https://github.com/team/test/raw/main/Test.ipa",
                    "https://github.com/team/test/releases/download/v1/%2e%2e%2fTest.ipa",
                    "https://user@github.com/team/test/releases/download/v1/Test.ipa",
                    "https://gitlab.com/team/test/-/releases/v1/downloads/Test.zip"] {
            precondition(Lookup.DirectAsset(url) == nil)
        }
        let latestAsset = Lookup.Asset(name: "DroidDeck.ipa", state: "uploaded",
            browser_download_url: URL(string: "https://github.com/Droid-Deck/DroidDeck-iOS/releases/download/v0.3.24/DroidDeck.ipa")!)
        let latest = Lookup.Release(tag_name: "v0.3.24", draft: false, prerelease: false, assets: [latestAsset], published_at: Date())
        precondition(directOld?.asset(in: latest) == nil, "An old link must not get the latest checksum or tag")
        let stale = Lookup.Receipt(selection: .init(repository: directOld!.repository!.sourceURL.absoluteString,
                           asset: latestAsset.name, tag: latest.tag_name, publishedAt: latest.published_at),
                           bundleIdentifier: "test.droiddeck", installedVersion: "0.3.24")
        func installed(_ version: String, id: String = "test.droiddeck") -> Lookup.InstalledApp {
            .init(id: id, name: "DroidDeck", version: version)
        }
        precondition(stale.isUpdate(latest, asset: latestAsset, installed: installed("0.3.21")))
        precondition(!stale.isUpdate(latest, asset: latestAsset, installed: installed("0.3.24")))
        precondition(!stale.isUpdate(latest, asset: latestAsset, installed: installed("0.3.25")))
        precondition(!stale.isUpdate(latest, asset: latestAsset, installed: installed("0.3.21", id: "other.app")))
        precondition(!stale.isUpdate(latest, asset: latestAsset, installed: nil))
        let manual = Lookup.Receipt(selection: .init(repository: stale.selection.repository,
                            asset: latestAsset.name, tag: "", publishedAt: nil),
                            bundleIdentifier: "test.droiddeck", installedVersion: "0.3.21")
        precondition(manual.isUpdate(latest, asset: latestAsset, installed: installed("0.3.21")))
        precondition(Lookup.Receipt.compareVersions("v1.2.10", "1.2.9") == .orderedDescending)
        precondition(Lookup.Receipt.compareVersions("v1.2", "1.2.0") == .orderedSame)
        precondition(Lookup.Receipt.compareVersions("some-tag", "1.2") == nil)
        func manicAsset(_ filename: String) -> Lookup.Asset {
            .init(name: filename, state: "uploaded",
                  browser_download_url: URL(string: "https://github.com/Manic-EMU/ManicEMU/releases/download/v2.1.0/" + filename)!)
        }
        let phone = manicAsset("ManicEMU.v2.1.0.SideloadJIT.ipa")
        let watch = manicAsset("ManicEMU.v2.1.0.SideloadJIT.WithWatchOS.ipa")
        let tv = manicAsset("ManicEMUTV.v2.1.0.SideloadJIT.ipa")
        let manic = Lookup.Release(tag_name: "v2.1.0", draft: false, prerelease: false,
                                  assets: [phone, watch, tv], published_at: Date())
        let manicSelection = Lookup.Selection(repository: "https://github.com/manic-emu/manicemu",
                                 asset: "ManicEMU.v2.0.2.SideloadJIT.ipa", tag: "v2.0.2", publishedAt: nil)
        let manicReceipt = Lookup.Receipt(selection: manicSelection, bundleIdentifier: "test.manic", installedVersion: "2.0.2")
        let manicInstalled = installed("2.0.2", id: "test.manic")
        precondition(manicReceipt.isUpdate(manic, asset: phone, installed: manicInstalled))
        precondition(!manicReceipt.isUpdate(manic, asset: watch, installed: manicInstalled))
        precondition(!manicReceipt.isUpdate(manic, asset: tv, installed: manicInstalled))
        precondition(!manicReceipt.isUpdate(manic, asset: phone, installed: installed("2.1.0", id: "test.manic")))
        let formatDuplicate = manicAsset("ManicEMU.2.1.0.SideloadJIT.ipa")
        let ambiguous = Lookup.Release(tag_name: "v2.1.0", draft: false, prerelease: false,
                                       assets: [phone, formatDuplicate], published_at: Date())
        precondition(manicReceipt.matchingAsset(in: ambiguous) == nil)
        precondition(!manicReceipt.matchesVariant(filename: "ManicEMU.v2.1.0.1.SideloadJIT.ipa", tag: "v2.1.0"))
        precondition(manicReceipt.matchesVariant(filename: phone.name, tag: "v2.1.0"))
        print("Direct Git IPA tracking and installed-version comparison passed")
        let releasesPage = try Lookup.Repository("https://github.com/Example/Project/releases")
        precondition(releasesPage.slug == repo.slug)

        for invalid in ["http://github.com/Example/Project", "https://github.com.evil.com/Example/Project",
                        "https://github.com@evil.com/Example/Project", "https://x@github.com/Example/Project",
                        "https://github.com:443/Example/Project", "https://github.com/Example//Project",
                        "https://github.com/Example/%2e%2e", "https://github.com/Example/Project/tree/main",
                        "https://github.com/Example/Project?foo=bar", "https://github.com/Example/Project#readme"] {
            do {
                _ = try Lookup.Repository(invalid)
                fatalError("Accepted invalid URL: \(invalid)")
            } catch Lookup.LookupError.invalidRepository {}
        }

        func asset(_ name: String, slug: String = repo.slug, host: String = "github.com", state: String = "uploaded") -> [String: String] {
            ["name": name, "browser_download_url": "https://\(host)/\(slug)/releases/download/v1/\(name)", "state": state]
        }

        func response(_ status: Int = 200, _ headers: [String: String] = [:]) -> HTTPURLResponse {
            HTTPURLResponse(url: repo.request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        }

        func release(_ assets: [[String: String]], draft: Bool = false, prerelease: Bool = false) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "tag_name": "v1", "draft": draft, "prerelease": prerelease, "assets": assets
            ])
        }

        func expectError(_ expected: Lookup.LookupError, _ data: Data, _ http: HTTPURLResponse) throws {
            do {
                _ = try Lookup.decode(data, response: http, repository: repo)
                fatalError("Expected \(expected)")
            } catch let error as Lookup.LookupError {
                precondition(error == expected, "Got \(error), expected \(expected)")
            }
        }

        let data = try release([asset("Base.ipa"), asset("Combined+Extra.IPA"), asset("notes.zip"),
                                asset("WrongRepo.ipa", slug: "Other/Project"),
                                asset("WrongHost.ipa", host: "example.org"), asset("Incomplete.ipa", state: "new")])
        let result = try Lookup.decode(data, response: response(), repository: repo)
        precondition(result.tag_name == "v1")
        precondition(result.assets.map(\.name) == ["Base.ipa", "Combined+Extra.IPA"])

        try expectError(.noIPA, release([asset("app.apk")]), response())
        try expectError(.unavailable, release([asset("Base.ipa")], draft: true), response())
        try expectError(.unavailable, release([asset("Base.ipa")], prerelease: true), response())
        try expectError(.unavailable, Data("<html>".utf8), response())
        try expectError(.notFound, Data(), response(404))
        try expectError(.rateLimited, Data(), response(403, ["X-RateLimit-Remaining": "0"]))
        try expectError(.rateLimited, Data(), response(429))
        try expectError(.unavailable, Data(), response(503))
        print("PASS: repository parsing, release filtering, and eight error cases")

        let fakeToken = "github_pat_TEST_NOT_A_REAL_TOKEN_abc123"
        precondition(GitTokenStore.normalized(" \(fakeToken)\n") == fakeToken)
        precondition(GitTokenStore.normalized("github_pat_x\nFake-Header: x") == nil)
        precondition(GitTokenStore.normalized("ghp_TEST_NOT_A_REAL_TOKEN_abc123") == nil)
        let authenticated = GitProviderAPI.authorized(repo.request, token: fakeToken)
        precondition(authenticated.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeToken)")
        precondition(GitProviderAPI.authorized(repo.request, token: nil).value(forHTTPHeaderField: "Authorization") == nil)
        for address in ["https://github.com/Example/Project/releases/download/v1/Base.ipa",
                        "https://raw.githubusercontent.com/Example/Project/main/icon.png",
                        "https://avatars.githubusercontent.com/u/123",
                        "https://api.github.com.evil.test/x", "http://api.github.com/repos/Example/Project",
                        "https://user@api.github.com/x", "https://api.github.com:444/x"] {
            let request = URLRequest(url: URL(string: address)!)
            precondition(!GitProviderAPI.isAPI(request.url))
            precondition(GitProviderAPI.authorized(request, token: fakeToken).value(forHTTPHeaderField: "Authorization") == nil)
        }
        try expectError(.unauthorized, Data(), response(401))
        print("PASS: optional fine-grained token, API-only headers and redirect allowlist, unauthorized handling")

        precondition(Lookup.sourceSummary(nil) == nil)
        precondition(Lookup.sourceSummary(" \n\t ") == nil)
        precondition(Lookup.sourceSummary("  An iOS emulator.\nBuilt for small screens. ") ==
                     "An iOS emulator. Built for small screens.")

        precondition(Lookup.readmeSummary("# App\n\n[![badge](badge.png)](https://example.com)\n<sub>Video demo</sub>\n\nRuns your **library** on an iPhone with [Example](https://example.com).\nOffline too.\n\n## Installation\nInstructions") == "Runs your library on an iPhone with Example. Offline too.")
        precondition(Lookup.readmeSummary("# App\n\n![Logo](icon.png)\n\n```bash\nsudo install foo\n```\n\n") == nil)
        precondition(Lookup.readmeSummary(String(repeating: "word ", count: 100))?.count ?? 999 <= 200)
        let metadataIcon = Lookup.gitLabRawFileURL(42, path: "app/AppIcon60x60@3x.png")!
        precondition(metadataIcon.absoluteString == "https://gitlab.com/api/v4/projects/42/repository/files/app%2FAppIcon60x60%403x.png/raw?ref=HEAD")
        precondition(!GitProviderAPI.isAPI(metadataIcon, provider: .gitlab))
        print("PASS: bounded README description, app icon URL, and token isolation")

        if CommandLine.arguments.contains("--gitlab-droiddeck") {
            let repo = try Lookup.Repository("https://gitlab.com/droiddeck/DroidDeck-iOS")
            let project = try await Lookup.loadGitLabProject(repo)
            let release = try await Lookup.load(repo)
            let presentation = await Lookup.loadPresentation(repo)
            precondition(repo.displayName(publishedName: presentation.repositoryName) == "DroidDeck")
            precondition(presentation.summary?.localizedCaseInsensitiveContains("Steam") == true)
            guard let icon = presentation.icon else { fatalError("Missing GitLab icon") }
            let (data, response) = try await URLSession.shared.data(from: icon)
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            precondition(data.prefix(8) == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
            print("PASS: live public GitLab DroidDeck source: \(release.tag_name), project \(project.id), \(presentation.summary ?? ""), PNG icon \(data.count) bytes")
        }

        let droidDeck = try Lookup.Repository("https://GitHub.com/Droid-Deck/DroidDeck-iOS/releases/")
        precondition(droidDeck.sourceURL.absoluteString == "https://github.com/droid-deck/droiddeck-ios")
        precondition(droidDeck.displayName(publishedName: "DroidDeck-iOS") == "DroidDeck")
        precondition(droidDeck.displayName(publishedName: "Studio_Toolkit") == "Studio Toolkit")
        precondition(droidDeck.displayName(publishedName: nil) == "DroidDeck")
        let receipt = Lookup.Receipt(
            selection: .init(repository: droidDeck.sourceURL.absoluteString, asset: "DroidDeck.ipa",
                             tag: "v0.3.21", publishedAt: Date(timeIntervalSince1970: 100)),
            bundleIdentifier: "test.droiddeck")
        let nextAsset = Lookup.Asset(name: "DroidDeck.ipa", state: "uploaded",
                                     browser_download_url: URL(string: "https://github.com/Droid-Deck/DroidDeck-iOS/releases/download/v0.3.22/DroidDeck.ipa")!)
        let otherAsset = Lookup.Asset(name: "Another.ipa", state: "uploaded", browser_download_url: nextAsset.browser_download_url)
        let nextRelease = Lookup.Release(tag_name: "v0.3.22", draft: false, prerelease: false,
                                         assets: [nextAsset, otherAsset], published_at: Date(timeIntervalSince1970: 200))
        let current = installed("0.3.21")
        precondition(receipt.isUpdate(nextRelease, asset: nextAsset, installed: current))
        precondition(!receipt.isUpdate(nextRelease, asset: otherAsset, installed: current))
        let olderRelease = Lookup.Release(tag_name: "v0.3.20", draft: false, prerelease: false,
                                          assets: [nextAsset], published_at: Date(timeIntervalSince1970: 99))
        precondition(!receipt.isUpdate(olderRelease, asset: nextAsset, installed: current))
        let reissuedTag = Lookup.Release(tag_name: "v0.3.21", draft: false, prerelease: false,
                                         assets: [nextAsset], published_at: Date(timeIntervalSince1970: 200))
        precondition(!receipt.isUpdate(reissuedTag, asset: nextAsset, installed: current))
        // Non-version tags use publication order only while the actual installed
        // bundle version still matches the recorded install.
        let opaque = Lookup.Receipt(selection: .init(repository: receipt.selection.repository,
                            asset: nextAsset.name, tag: "build-abc", publishedAt: Date(timeIntervalSince1970: 100)),
                            bundleIdentifier: receipt.bundleIdentifier, installedVersion: "0.3.21")
        let later = Lookup.Release(tag_name: "build-def", draft: false, prerelease: false,
                                  assets: [nextAsset], published_at: Date(timeIntervalSince1970: 200))
        precondition(opaque.isUpdate(later, asset: nextAsset, installed: current))
        precondition(!opaque.isUpdate(later, asset: nextAsset, installed: installed("0.3.20")))
        let suite = "LiveContainer.GitHubReleaseTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["https://example.com/apps.json"], forKey: Lookup.sourceURLsKey)
        precondition(!Lookup.isSaved(droidDeck, defaults: defaults))
        precondition(Lookup.saveSource(droidDeck, defaults: defaults))
        precondition(!Lookup.saveSource(droidDeck, defaults: defaults))
        let equivalent = try Lookup.Repository("https://github.com/droid-deck/droiddeck-ios.git")
        precondition(Lookup.isSaved(equivalent, defaults: defaults))
        precondition(defaults.stringArray(forKey: Lookup.sourceURLsKey) == [
            "https://example.com/apps.json", droidDeck.sourceURL.absoluteString
        ])
        Lookup.record(receipt.selection, bundleIdentifier: receipt.bundleIdentifier, defaults: defaults)
        let reopened = UserDefaults(suiteName: suite)!
        let saved = Lookup.repositoryReceipts(from: reopened.data(forKey: Lookup.receiptsKey)!, repositories: [receipt.selection.repository]).first
        precondition(saved == receipt)
        let nextSelection = Lookup.Selection(repository: receipt.selection.repository, asset: nextAsset.name,
                                             tag: nextRelease.tag_name, publishedAt: nextRelease.published_at)
        precondition(Lookup.expectedBundle(for: nextSelection, defaults: reopened) == receipt.bundleIdentifier)
        Lookup.record(nextSelection, bundleIdentifier: receipt.bundleIdentifier, defaults: reopened)
        let updated = Lookup.repositoryReceipts(from: reopened.data(forKey: Lookup.receiptsKey)!, repositories: [receipt.selection.repository]).first
        precondition(updated?.isUpdate(nextRelease, asset: nextAsset, installed: installed("0.3.22")) == false)
        print("PASS: persistent receipts, newer-release detection, variant matching, and downgrade rejection")

        let abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        typealias Integrity = Lookup.Integrity
        let missing = Integrity(publishedDigest: nil)
        precondition(missing.requirement == .missing)
        let upper = Integrity(publishedDigest: "SHA256:" + abc.uppercased())
        precondition(upper.requirement == .sha256(abc))
        for raw in ["sha256:", "sha256:" + String(repeating: "z", count: 64), "sha1:" + abc, ""] {
            precondition(Integrity(publishedDigest: raw).requirement == .invalid)
        }
        let savedMissing = try JSONDecoder().decode(Integrity.self, from: JSONEncoder().encode(missing))
        precondition(savedMissing.requirement == .missing)
        var withDigest = asset("Base.ipa")
        withDigest["digest"] = "sha256:" + abc
        let parsed = try Lookup.decode(release([withDigest, asset("Legacy.ipa")]), response: response(), repository: repo)
        precondition(parsed.assets.map { $0.integrity.requirement } == [.sha256(abc), .missing])

        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try Data("abc".utf8).write(to: fixture)
        try Integrity.verify(file: fixture, expectedSHA256: abc)
        try Data("abd".utf8).write(to: fixture)
        do {
            try Integrity.verify(file: fixture, expectedSHA256: abc)
            fatalError("Accepted a modified download")
        } catch Integrity.VerificationError.mismatch {}
        print("PASS: release digest decoding, missing and malformed values, matching bytes and tamper rejection")

        let gitlab = try Lookup.Repository("https://gitlab.com/Group/Subgroup/Example-iOS/-/releases")
        precondition(gitlab.provider == .gitlab)
        precondition(gitlab.sourceURL.absoluteString == "https://gitlab.com/group/subgroup/example-ios")
        precondition(gitlab.gitLabProjectEndpoint.absoluteString ==
                     "https://gitlab.com/api/v4/projects/group%2Fsubgroup%2Fexample-ios")
        if case .repository(let repo) = Lookup.installTarget(for: gitlab.sourceURL.absoluteString) {
            precondition(repo.provider == .gitlab)
        } else { fatalError("GitLab link did not use repo lookup") }
        let glToken = "glpat-TEST-NOT-A-REAL-TOKEN"
        let gitlabAPI = URLRequest(url: gitlab.gitLabProjectEndpoint)
        let gitlabAuth = GitProviderAPI.authorized(gitlabAPI, token: glToken, provider: .gitlab)
        precondition(gitlabAuth.value(forHTTPHeaderField: "PRIVATE-TOKEN") == glToken)
        precondition(gitlabAuth.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(GitProviderAPI.authorized(gitlabAPI, token: fakeToken, provider: .gitlab)
            .value(forHTTPHeaderField: "PRIVATE-TOKEN") == nil)
        for address in ["https://gitlab.com/group/subgroup/example-ios/-/releases/v1/downloads/App.ipa",
                        "https://gitlab.com/api/v4/user",
                        "https://gitlab.com/api/v4/projects/42/packages/generic/releases/v1/Test.ipa", "https://gitlab.example.com/api/v4/projects/1",
                        "https://api.github.com/repos/Owner/Repo", "http://gitlab.com/api/v4/projects/1"] {
            let request = URLRequest(url: URL(string: address)!)
            precondition(!GitProviderAPI.isAPI(request.url, provider: .gitlab))
            precondition(GitProviderAPI.authorized(request, token: glToken, provider: .gitlab)
                .value(forHTTPHeaderField: "PRIVATE-TOKEN") == nil)
        }
        let project = Lookup.GitLabProject(id: 42, name: "Example", path_with_namespace: gitlab.slug,
                                           visibility: "public", description: nil, avatar_url: nil, namespace: nil)
        let glRelease = Data(#"{"tag_name":"v2","released_at":"2025-01-02T11:22:33.040Z","assets":{"links":[{"url":"https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/App.ipa"},{"url":"https://gitlab.com/Group/Subgroup/Example-iOS/-/uploads/0123456789abcdef0123456789abcdef/Second.ipa"},{"url":"https://gitlab.com/Other/Project/-/uploads/0123456789abcdef0123456789abcdef/Third.ipa"},{"url":"https://example.com/Different.ipa"},{"url":"https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/Readme.txt"}]}}"#.utf8)
        let parsedGitLab = try Lookup.decodeGitLab(glRelease, project: project)
        precondition(parsedGitLab.tag_name == "v2")
        precondition(parsedGitLab.assets.map(\.name) == ["App.ipa", "Second.ipa"])
        precondition(parsedGitLab.assets.allSatisfy { $0.integrity.requirement == .missing })
        // GitLab's package registry accepts either a numeric ID or one encoded project path.
        let encodedLinks = Data(#"{"tag_name":"v2","released_at":"2025-01-02T11:22:33Z","assets":{"links":[{"url":"https://gitlab.com/api/v4/projects/Group%2FSubgroup%2FExample-iOS/packages/generic/release/v2/Public%2Eipa","direct_asset_url":"https://gitlab.com/Group/Subgroup/Example-iOS/-/releases/v2/downloads/Public.ipa"},{"url":"https://gitlab.com/api/v4/projects/Group%2FSubgroup%2FOther/packages/generic/release/v2/Other.ipa"}]}}"#.utf8)
        let encodedRelease = try Lookup.decodeGitLab(encodedLinks, project: project)
        precondition(encodedRelease.assets.map(\.name) == ["Public.ipa"])
        precondition(encodedRelease.assets.first?.browser_download_url.path.contains("/-/releases/") == true)
        let app = encodedRelease.assets[0]
        for track in [false, true] {
            let context = Lookup.InstallContext(repository: gitlab, release: encodedRelease, asset: app, trackSource: track)
            let decoded = try JSONDecoder().decode(Lookup.InstallContext.self, from: JSONEncoder().encode(context))
            precondition(decoded == context && (decoded.selection != nil) == track)
            precondition(decoded.integrity.requirement == .missing)
        }
        print("PASS: encoded GitLab package, same-project release alias, and install context")
        let privateProject = Lookup.GitLabProject(id: 42, name: "Example", path_with_namespace: gitlab.slug,
                                                  visibility: "private", description: nil, avatar_url: nil, namespace: nil)
        do {
            _ = try Lookup.decodeGitLab(glRelease, project: privateProject)
            fatalError("Accepted a private GitLab project")
        } catch Lookup.LookupError.notFound {}
        print("PASS: GitLab nested project, separated credential scope, public IPA links, and private rejection")

        // Regression: public exact latest alias pins a specific asset and keeps
        // its checksum even when tracking is disabled.
        let alias = Lookup.DirectAsset("https://github.com/Example/Project/releases/latest/download/App.ipa")!
        let shaAsset = Lookup.Asset(name: "App.ipa", state: "uploaded",
            browser_download_url: URL(string: "https://github.com/Example/Project/releases/download/v2/App.ipa")!,
            digest: "sha256:" + abc)
        let shaRelease = Lookup.Release(tag_name: "v2", draft: false, prerelease: false,
            assets: [shaAsset], published_at: Date(), repositoryURL: repo.sourceURL.absoluteString)
        precondition(alias.asset(in: shaRelease) == shaAsset)
        precondition(Lookup.DirectAsset(alias.url.absoluteString + "?download=1")?.asset(in: shaRelease) == shaAsset)
        precondition(Lookup.DirectAsset("https://github.com/Other/Project/releases/latest/download/App.ipa")!.asset(in: shaRelease) == nil)
        for track in [false, true] {
            let context = Lookup.InstallContext(repository: repo, release: shaRelease, asset: shaAsset, trackSource: track)
            precondition(context.integrity.requirement == .sha256(abc) && (context.selection != nil) == track)
        }
        let numericPackage = Lookup.DirectAsset("https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/App.ipa")!
        precondition(numericPackage.projectID == 42 && numericPackage.repository == nil)
        if case .direct = Lookup.installTarget(for: numericPackage.url.absoluteString) {} else { fatalError("Generic package URL was treated as a repository") }
        precondition(numericPackage.asset(in: parsedGitLab)?.name == "App.ipa")
        let encodedPackage = Lookup.DirectAsset("https://gitlab.com/api/v4/projects/Group%2FSubgroup%2FExample-iOS/packages/generic/release/v2/Public%2Eipa")!
        precondition(encodedPackage.repository?.sourceURL == gitlab.sourceURL)
        precondition(encodedPackage.asset(in: encodedRelease) == app)
        precondition(Lookup.DirectAsset("https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/%2e%2e%2fApp.ipa") == nil)
        let companionRelease = Data(#"{"tag_name":"v2","released_at":"2025-01-02T11:22:33Z","assets":{"links":[{"url":"https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/App.ipa"},{"url":"https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/App.ipa.sha256"},{"url":"https://gitlab.com/api/v4/projects/43/packages/generic/release/v2/App.ipa.sha256"}]}}"#.utf8)
        let companion = try Lookup.decodeGitLab(companionRelease, project: project).assets[0]
        precondition(companion.checksumURL?.absoluteString == "https://gitlab.com/api/v4/projects/42/packages/generic/release/v2/App.ipa.sha256")
        precondition(Lookup.parseCompanion(Data((abc + "  App.ipa\n").utf8), filename: "App.ipa").requirement == .sha256(abc))
        precondition(Lookup.parseCompanion(Data((abc + " *App.ipa\n").utf8), filename: "App.ipa").requirement == .sha256(abc))
        for invalid in [abc + "  Other.ipa", abc + "\n" + abc, "sha1:" + abc, String(repeating: "a", count: 4097)] {
            precondition(Lookup.parseCompanion(Data(invalid.utf8), filename: "App.ipa").requirement == .invalid)
        }
        // Legacy single-repo receipt migrates only the replaced bundle, not
        // other distinct apps. Ambiguity suppresses automatic update claims.
        defaults.set(try JSONEncoder().encode([manicSelection.repository: manicReceipt]), forKey: Lookup.receiptsKey)
        let tvSelection = Lookup.Selection(repository: manicSelection.repository, asset: tv.name, tag: manic.tag_name, publishedAt: nil)
        Lookup.record(tvSelection, bundleIdentifier: "test.manic.tv", installedVersion: "2.1.0", defaults: defaults)
        let both = Lookup.repositoryReceipts(from: defaults.data(forKey: Lookup.receiptsKey)!, repositories: [manicSelection.repository])
        precondition(both.count == 2 && Lookup.receipt(for: phone, release: manic, among: both)?.bundleIdentifier == "test.manic")
        precondition(Lookup.receipt(for: tv, release: manic, among: both)?.bundleIdentifier == "test.manic.tv")
        let replacement = Lookup.Selection(repository: manicSelection.repository, asset: watch.name, tag: manic.tag_name, publishedAt: nil)
        Lookup.record(replacement, bundleIdentifier: "test.manic", defaults: defaults)
        let replaced = Lookup.repositoryReceipts(from: defaults.data(forKey: Lookup.receiptsKey)!, repositories: [manicSelection.repository])
        precondition(replaced.count == 2 && Lookup.receipt(for: phone, release: manic, among: replaced) == nil)
        precondition(Lookup.receipt(for: watch, release: manic, among: replaced)?.bundleIdentifier == "test.manic")
        let cooldown = GitProviderAPI.Cooldowns()
        let now = Date()
        let throttled = HTTPURLResponse(url: repo.request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After":"120"])!
        await cooldown.observe(throttled, provider: .github, authenticated: false, now: now)
        do { try await cooldown.check(.github, authenticated: false, now: now); fatalError("Cooldown ignored") }
        catch Lookup.LookupError.rateLimited {}
        try await cooldown.check(.gitlab, authenticated: false, now: now)
        try await cooldown.check(.github, authenticated: true, now: now)
        try await cooldown.check(.github, authenticated: false, now: now.addingTimeInterval(121))
        let present = Lookup.Presentation(repositoryName: "Name", summary: "Summary", icon: URL(string: "https://example.com/icon.png"), publisher: "Owner")
        let unavailable = Lookup.Presentation(repositoryName: nil, summary: nil, icon: nil, publisher: nil)
        precondition(unavailable.preservingMissingFields(from: present) == present)
        print("PASS: audit regressions: pinned aliases, independent checksum, exact package URLs, companions, migrated multi-app receipts, cooldown and metadata recovery")

        // Project attachment hosting: legacy and numeric URLs must resolve
        // only against exact same-project release links. Do not accept raw,
        // malformed, cross-project, or guessed path/filename variants.
        let hash = "ffcabf817a1908ff72be07e10b0a1f7d"
        let legacyAttachment = "https://gitlab.com/Group/Subgroup/Example-iOS/uploads/" + hash + "/Legacy.ipa"
        let numericAttachment = "https://gitlab.com/-/project/42/uploads/" + hash + "/Numeric.ipa"
        let aliasAttachment = "https://gitlab.com/Group/Subgroup/Example-iOS/-/releases/v2/downloads/Numeric.ipa"
        let wrongProject = numericAttachment.replacingOccurrences(of: "/42/", with: "/43/")
        let wrongSlug = legacyAttachment.replacingOccurrences(of: "/Example-iOS/", with: "/Other/")
        let malformed = legacyAttachment.replacingOccurrences(of: hash, with: "invalid")
        let unsafePath = legacyAttachment.replacingOccurrences(of: "/Legacy.ipa", with: "/%2e%2e%2fLegacy.ipa")
        let wrongTagAlias = aliasAttachment.replacingOccurrences(of: "/v2/", with: "/v1/")
        let linkObjects: [[String: String]] = [
            ["url": legacyAttachment, "direct_asset_url": legacyAttachment],
            ["url": numericAttachment, "direct_asset_url": aliasAttachment],
            ["url": wrongProject, "direct_asset_url": aliasAttachment],
            ["url": wrongSlug, "direct_asset_url": aliasAttachment],
            ["url": malformed, "direct_asset_url": aliasAttachment],
            ["url": unsafePath, "direct_asset_url": aliasAttachment]
        ]
        let attachmentData = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v2", "released_at": "2025-01-02T11:22:33Z", "assets": ["links": linkObjects]
        ])
        let attachRelease = try Lookup.decodeGitLab(attachmentData, project: project)
        precondition(attachRelease.assets.map(\.name) == ["Legacy.ipa", "Numeric.ipa"])
        precondition(attachRelease.assets[1].browser_download_url.absoluteString == aliasAttachment)
        for url in [legacyAttachment, numericAttachment, aliasAttachment] {
            let direct = Lookup.DirectAsset(url)!
            if case .direct = Lookup.installTarget(for: url) {} else { fatalError("Attachment incorrectly classified") }
            precondition(direct.asset(in: attachRelease) != nil)
            let asset = direct.asset(in: attachRelease)!
            for track in [false, true] {
                let context = Lookup.InstallContext(repository: gitlab, release: attachRelease, asset: asset, trackSource: track)
                precondition(context.integrity.requirement == .missing && (context.selection != nil) == track)
            }
        }
        precondition(Lookup.DirectAsset(numericAttachment)!.projectID == 42)
        precondition(Lookup.DirectAsset(legacyAttachment)!.repository?.sourceURL == gitlab.sourceURL)
        for url in [wrongProject, wrongSlug, legacyAttachment.replacingOccurrences(of: "/Legacy.ipa", with: "/Other.ipa")] {
            precondition(Lookup.DirectAsset(url)!.asset(in: attachRelease) == nil)
        }
        for url in [malformed, unsafePath, numericAttachment.replacingOccurrences(of: "/42/", with: "/042/")] {
            precondition(Lookup.DirectAsset(url) == nil)
            if case .invalidGitAttachment = Lookup.installTarget(for: url) {} else { fatalError("Malformed attachment fell through: " + url) }
        }
        for bad in [wrongProject, wrongSlug, malformed, unsafePath,
                    "https://other.example/Group/Subgroup/Example-iOS/uploads/" + hash + "/Legacy.ipa"] {
            let invalidData = try JSONSerialization.data(withJSONObject: [
                "tag_name": "v2", "released_at": "2025-01-02T11:22:33Z",
                "assets": ["links": [["url": bad, "direct_asset_url": aliasAttachment]]]
            ])
            do {
                _ = try Lookup.decodeGitLab(invalidData, project: project)
                fatalError("Invalid underlying attachment accepted: " + bad)
            } catch Lookup.LookupError.noIPA {}
        }
        let wrongAliasData = try JSONSerialization.data(withJSONObject: [
            "tag_name": "v2", "released_at": "2025-01-02T11:22:33Z",
            "assets": ["links": [["url": numericAttachment, "direct_asset_url": wrongTagAlias]]]
        ])
        let pinned = try Lookup.decodeGitLab(wrongAliasData, project: project)
        precondition(pinned.assets[0].browser_download_url.absoluteString == numericAttachment)
        print("PASS: exact GitLab project attachments, canonical pinned alias, tracking and malformed/cross-project rejection")

        // Artwork hierarchy is explicit: app art vs repository/publisher avatar,
        // exact asset association vs a unique conventional single-app image.
        let publisherAvatar = URL(string: "https://avatars.githubusercontent.com/u/123")!
        let publisherOnly = Lookup.Presentation(repositoryName: "Name", summary: "Description",
                                                 icon: nil, publisher: "Owner", publisherIcon: publisherAvatar)
        precondition(publisherOnly.sourceIcon == publisherAvatar && publisherOnly.icon == nil)
        let appArt = URL(string: "https://raw.githubusercontent.com/Example/Project/main/app/icon.png")!
        let appPresentation = Lookup.Presentation(repositoryName: "Name", summary: "Description",
                                                  icon: appArt, publisher: "Owner", publisherIcon: publisherAvatar)
        precondition(appPresentation.sourceIcon == appArt && appPresentation.icon == appArt)
        precondition(unavailable.preservingMissingFields(from: appPresentation) == appPresentation)
        precondition(Lookup.iconInitials("Wrath-compatibility") == "WC")
        precondition(Lookup.iconInitials("Bông Yeu") == "BY")
        precondition(Lookup.iconInitials("  ") == "?")
        precondition(Lookup.conventionalIconPath(["app/AppIcon60x60@3x.png", "icon.png"]) == "app/AppIcon60x60@3x.png")
        precondition(Lookup.conventionalIconPath(["Demo/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png"]) ==
                     "Demo/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png")
        precondition(Lookup.conventionalIconPath(["docs/icon.png", "screenshots/screen.png"]) == nil)
        precondition(Lookup.conventionalIconPath(["A/AppIcon.appiconset/icon.png", "B/AppIcon.appiconset/icon.png"]) == nil)
        precondition(Lookup.encodedRepositoryPath("../icon.png") == nil)
        precondition(Lookup.encodedRepositoryPath("Some App/icon.png") == "Some%20App/icon.png")
        let iconReleaseData = try release([asset("Base.ipa"), asset("Base.png"), asset("AppIcon.png"),
                                           asset("Other.ipa"), asset("Other.png", slug: "Other/Project")])
        let iconRelease = try Lookup.decode(iconReleaseData, response: response(), repository: repo)
        precondition(iconRelease.assets.count == 2 && iconRelease.assets[0].iconURL?.lastPathComponent == "Base.png")
        precondition(iconRelease.assets[1].iconURL == nil && iconRelease.iconURL?.lastPathComponent == "AppIcon.png")
        let iconPayload = Data([1, 2, 3])
        let iconApp = Lookup.InstalledApp(id: "test.manic", name: "Manic", version: "2.0.2", iconPNG: iconPayload)
        precondition(Lookup.verifiedInstalledArtwork(for: phone, release: manic, receipts: [manicReceipt], installed: [iconApp]) == iconPayload)
        precondition(Lookup.verifiedInstalledArtwork(for: watch, release: manic, receipts: [manicReceipt], installed: [iconApp]) == nil)
        precondition(Lookup.verifiedInstalledArtwork(for: phone, release: manic, receipts: [manicReceipt], installed: [iconApp, iconApp]) == nil)
        precondition(Lookup.verifiedInstalledArtwork(for: phone, release: manic, receipts: [manicReceipt],
            installed: [.init(id: iconApp.id, name: iconApp.name, version: "2.1.0", iconPNG: iconPayload)]) == nil)
        let manualIconReceipt = Lookup.Receipt(selection: .init(repository: manicSelection.repository, asset: phone.name,
                                               tag: "", publishedAt: nil), bundleIdentifier: iconApp.id, installedVersion: iconApp.version)
        precondition(Lookup.verifiedInstalledArtwork(for: phone, release: manic, receipts: [manualIconReceipt], installed: [iconApp]) == nil)
        print("PASS: app artwork vs publisher avatar, exact release images, conventional icon paths, safe tracked installed artwork, initials")

        if CommandLine.arguments.contains("--gitlab-ipa") {
            let repo = try Lookup.Repository("https://gitlab.com/xte/openjoystickdriver/OpenJoystickDriver")
            let release = try await Lookup.load(repo)
            precondition(release.assets.contains { $0.name.hasSuffix(".ipa") })
            print("PASS: live OpenJoystickDriver \(release.tag_name) lists \(release.assets.map(\.name))")
        }

        if CommandLine.arguments.contains("--gitlab") {
            let publicRepo = try Lookup.Repository("https://gitlab.com/gitlab-org/cli")
            let realProject = try await Lookup.loadGitLabProject(publicRepo)
            precondition(realProject.visibility == "public")
            do {
                _ = try await Lookup.load(publicRepo)
                fatalError("Expected the public CLI release to contain no IPA")
            } catch Lookup.LookupError.noIPA {}
            print("PASS: live GitLab public project and latest release lookup; non-IPA assets rejected")
        }

        if CommandLine.arguments.contains("--droiddeck") {
            let latest = try await Lookup.load(droidDeck)
            let presentation = await Lookup.loadPresentation(droidDeck)
            precondition(presentation.publisher == "Droid-Deck")
            precondition(presentation.summary?.localizedCaseInsensitiveContains("Steam") == true)
            precondition(droidDeck.displayName(publishedName: presentation.repositoryName) == "DroidDeck")
            precondition(presentation.icon?.lastPathComponent == "AppIcon60x60@3x.png")
            print("PASS: DroidDeck publisher and actual app icon resolved from the repo")
            let prior = try await Lookup.load(droidDeck, tag: "v0.3.21")
            let choice = latest.assets.first(where: { $0.name == "DroidDeck.ipa" })!
            let existing = Lookup.Receipt(selection: .init(repository: droidDeck.sourceURL.absoluteString,
                                                          asset: choice.name, tag: prior.tag_name,
                                                          publishedAt: prior.published_at), bundleIdentifier: "test.droiddeck")
            precondition(prior.assets.contains(where: { $0.name == choice.name }))
            precondition(existing.isUpdate(latest, asset: choice, installed: installed("0.3.21")))
            print("PASS: GitHub DroidDeck metadata detected \(prior.tag_name) → \(latest.tag_name) for \(choice.name)")
        }

        if CommandLine.arguments.contains("--manic") {
            let repo = try Lookup.Repository("https://github.com/Manic-EMU/ManicEMU")
            let presentation = await Lookup.loadPresentation(repo)
            precondition(presentation.summary?.localizedCaseInsensitiveContains("emulator") == true)
            print("PASS: ManicEMU supplies a short repository description")
            let release = try await Lookup.load(repo)
            let names = release.assets.map(\.name)
            precondition(names.count >= 2)
            precondition(names.contains(where: { $0.contains("WithWatchOS") }))
            print("PASS: ManicEMU \(release.tag_name) exposes distinct IPA variants: \(names)")
        }

        if CommandLine.arguments.contains("--live") {
            let repository = try Lookup.Repository("https://github.com/LiveContainer/LiveContainer")
            let live = try await Lookup.load(repository)
            precondition(live.assets.count > 1)
            print("PASS: live release \(live.tag_name) yielded \(live.assets.map(\.name))")
            let selected = live.assets[0]
            let (file, response) = try await URLSession.shared.download(from: selected.browser_download_url)
            defer { try? FileManager.default.removeItem(at: file) }
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let header = try handle.read(upToCount: 4)
            precondition(header == Data([0x50, 0x4b, 0x03, 0x04]))
            if case .sha256(let expected) = selected.integrity.requirement {
                try Lookup.Integrity.verify(file: file, expectedSHA256: expected)
                print("PASS: GitHub SHA-256 verified for the downloaded official IPA")
            } else {
                print("Live test asset did not publish a usable SHA-256")
            }
            print("PASS: selected \(selected.name) downloads as an IPA archive")
        }
    }
}
