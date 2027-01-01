import UIKit

private struct AppReplaceOption {
    let nameOfFolderToInstall: String
    let appToReplace: LCAppModel?
}

extension LCAppListViewController {
    func handleAppRequest() {
        guard navigationController?.viewIfLoaded?.window != nil else { return }
        if let webPage = UserDefaults.standard.string(forKey: "webPageToOpen") {
            UserDefaults.standard.removeObject(forKey: "webPageToOpen")
            Task { await openWebView(urlString: webPage) }
        }
        guard let request = sharedModel.appRequest else { return }
        if navigationController?.topViewController !== self {
            closeNavigationView()
            return
        }
        sharedModel.appRequest = nil
        switch request {
        case .open(let url):
            handleURL(url: url)
        case .install(let url, let gitRelease):
            Task { await installFromUrl(urlStr: url.absoluteString, gitRelease: gitRelease) }
        }
    }

    func openWebView(urlString: String) async {
        guard var urlToOpen = URLComponents(string: urlString), urlToOpen.url != nil else {
            showError("lc.appList.urlInvalidError".loc)
            return
        }
        if urlToOpen.scheme == nil || urlToOpen.scheme! == "" {
            urlToOpen.scheme = "https"
        }

        if urlToOpen.scheme?.lowercased() == "itms-services" {
            await installFromPlist(urlStr: urlString)
            return
        }

        if urlToOpen.scheme != "https" && urlToOpen.scheme != "http" {
            var appToLaunch : LCAppModel? = nil
            var appListsToConsider = [sharedModel.apps]
            if sharedModel.isHiddenAppUnlocked || !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
                appListsToConsider.append(sharedModel.hiddenApps)
            }
            appLoop:
            for appList in appListsToConsider {
                for app in appList {
                    if let schemes = app.appInfo.urlSchemes() {
                        for scheme in schemes {
                            if let scheme = scheme as? String, scheme == urlToOpen.scheme {
                                appToLaunch = app
                                break appLoop
                            }
                        }
                    }
                }
            }

            guard let appToLaunch = appToLaunch else {
                showError("lc.appList.schemeCannotOpenError %@".localizeWithFormat(urlToOpen.scheme!))
                return
            }

            if appToLaunch.appInfo.isLocked && !sharedModel.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    showError(error.localizedDescription)
                    return
                }
            }

            do {
                try await appToLaunch.runApp(urlStr: urlToOpen.url!.absoluteString)
            } catch {
                showError(error.localizedDescription)
            }

            return
        }
        showBrowser(urlToOpen.url!)
    }

    func startInstallApp(_ fileUrl: URL) async {
        guard !installing, sharedModel.multiLCStatus != 2 else { return }
        installing = true
        defer { installing = false }
        do {
            try await installIpaFile(fileUrl)
            try FileManager.default.removeItem(at: fileUrl)
        } catch {
            showError(error.localizedDescription)
        }
    }

    nonisolated func decompress(_ path: String, _ destination: String ,_ progress: Progress) async -> Int32 {
        extract(path, destination, progress)
    }

    func installIpaFile(_ url: URL, gitSource: GitReleaseImport.Selection? = nil) async throws {
        let fm = FileManager()

        let progress = Progress.discreteProgress(totalUnitCount: 100)
        installProgress.progress = 0
        installObserver = progress.observe(\.fractionCompleted) { [weak self] p, _ in
            DispatchQueue.main.async {
                self?.installProgress.progress = Float(p.fractionCompleted)
            }
        }
        let decompressProgress = Progress.discreteProgress(totalUnitCount: 100)
        progress.addChild(decompressProgress, withPendingUnitCount: 80)
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let payloadPath = staging.appendingPathComponent("Payload", isDirectory: true)

        guard await decompress(url.path, staging.path, decompressProgress) == 0 else {
            throw "This IPA couldn’t be unpacked. It may be damaged or contain unsupported files.".loc
        }

        guard let payloadContents = try? fm.contentsOfDirectory(at: payloadPath,
                                                              includingPropertiesForKeys: [.isDirectoryKey],
                                                              options: [.skipsHiddenFiles]) else {
            throw "lc.appList.bundleNotFondError".loc
        }
        let applications = payloadContents.filter { candidate in
            candidate.pathExtension == "app" &&
                (try? candidate.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard let appFolderPath = applications.first, applications.count == 1 else {
            throw "The IPA must contain exactly one app in its Payload folder.".loc
        }

        let plist = appFolderPath.appendingPathComponent("Info.plist")
        guard let info = NSDictionary(contentsOf: plist),
              let bundleIdentifier = info["CFBundleIdentifier"] as? String,
              bundleIdentifier.range(of: #"^[A-Za-z0-9][A-Za-z0-9.\-]{0,254}$"#, options: .regularExpression) != nil,
              LCAppInfo(bundlePath: appFolderPath.path) != nil else {
            throw "lc.appList.infoPlistCannotReadError".loc
        }

        if let gitSource, let expected = GitReleaseImport.expectedBundle(for: gitSource),
           bundleIdentifier != expected {
            throw "This IPA has a different bundle identifier from the app previously installed from this source.".loc
        }

        var appRelativePath = "\(bundleIdentifier).app"
        var outputFolder = LCPath.bundlePath.appendingPathComponent(appRelativePath)
        var appToReplace : LCAppModel? = nil
        // Folder exist! show alert for user to choose which bundle to replace
        var sameBundleIdApp = sharedModel.apps.filter { app in
            return app.appInfo.bundleIdentifier() == bundleIdentifier
        }
        if sameBundleIdApp.count == 0 {
            sameBundleIdApp = sharedModel.hiddenApps.filter { app in
                return app.appInfo.bundleIdentifier() == bundleIdentifier
            }

            // we found a hidden app, we need to authenticate before proceeding
            if sameBundleIdApp.count > 0 && !sharedModel.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) {
                        return
                    }
                } catch {
                    showError(error.localizedDescription)
                    return
                }
            }

        }

        if fm.fileExists(atPath: outputFolder.path) || sameBundleIdApp.count > 0 {
            appRelativePath = "\(bundleIdentifier)_\(Int(CFAbsoluteTimeGetCurrent())).app"

            let alert = UIAlertController(title: "lc.appList.installation".loc,
                                          message: "lc.appList.installReplaceTip".loc, preferredStyle: .alert)
            let options: [(String, UIAlertAction.Style, AppReplaceOption)] = [
                ("lc.appList.installAsNew".loc, .default, AppReplaceOption(nameOfFolderToInstall: appRelativePath, appToReplace: nil))
            ] + sameBundleIdApp.map { app in
                let path = app.appInfo.relativeBundlePath!
                return (path, .destructive, AppReplaceOption(nameOfFolderToInstall: path, appToReplace: app))
            }
            guard let installOptionChosen = await choose(alert, choices: options, cancel: "lc.appList.abortInstallation".loc) else {
                return
            }

            if let appToReplace = installOptionChosen.appToReplace, appToReplace.uiIsShared {
                outputFolder = LCPath.lcGroupBundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            } else {
                outputFolder = LCPath.bundlePath.appendingPathComponent(installOptionChosen.nameOfFolderToInstall)
            }
            appRelativePath = installOptionChosen.nameOfFolderToInstall
            appToReplace = installOptionChosen.appToReplace
            if appToReplace != nil {
                try fm.removeItem(at: outputFolder)
            }
        }
        // Move it!
        try fm.moveItem(at: appFolderPath, to: outputFolder)
        let finalNewApp = LCAppInfo(bundlePath: outputFolder.path)
        finalNewApp?.relativeBundlePath = appRelativePath

        guard let finalNewApp else {
            showError("lc.appList.appInfoInitError".loc)
            return
        }

        // patch and sign it
        var signError : String? = nil
        var signSuccess = false
        await withUnsafeContinuation({ c in
            if appToReplace?.uiDontSign ?? false || LCUtils.appGroupUserDefault.bool(forKey: "LCDontSignApp") {
                finalNewApp.dontSign = true
            }
            finalNewApp.patchExecAndSignIfNeed(completionHandler: { success, error in
                signError = error
                signSuccess = success
                c.resume()
            }, progressHandler: { signProgress in
                if let signProgress { progress.addChild(signProgress, withPendingUnitCount: 20) }
            }, forceSign: false)
        })

        // Preserve the option to install an unsigned app.
        if let signError {
            showError(signSuccess ? "\("lc.appList.signSuccessWithError".loc)\n\n\(signError)" : signError.loc)
        }

        if let appToReplace {
            LCAppModel.copy(fromApp: appToReplace, toAppInfo: finalNewApp)
        } else {
            // Enable SDK version spoofing by default.
            finalNewApp.spoofSDKVersion = true
        }
        finalNewApp.installationDate = Date.now

        let model = LCAppModel(appInfo: finalNewApp, delegate: self)
        if let appToReplace {
            if let index = sharedModel.apps.firstIndex(of: appToReplace) {
                sharedModel.apps[index] = model
            } else if let index = sharedModel.hiddenApps.firstIndex(of: appToReplace) {
                sharedModel.hiddenApps[index] = model
            }
        } else {
            sharedModel.apps.append(model)
            if let urlSchemes = finalNewApp.urlSchemes() as? [String], !urlSchemes.isEmpty {
                UserDefaults.lcShared().mutableArrayValue(forKey: "LCGuestURLSchemes").addObjects(from: urlSchemes)
            }
        }
        if let gitSource, signSuccess, let bundleIdentifier = finalNewApp.bundleIdentifier() {
            GitReleaseImport.record(gitSource, bundleIdentifier: bundleIdentifier,
                                    installedVersion: finalNewApp.version())
        }
    }

    func startInstallFromUrl() {
        let presenter = promptPresenter
        guard !installing, sharedModel.multiLCStatus != 2,
              presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }

        let sheet = InstallFromURLSheetController { [weak self] choice in
            guard let self, !self.installing, self.sharedModel.multiLCStatus != 2 else { return }
            Task {
                switch choice {
                case .direct(let input):
                    await self.installFromUrl(urlStr: input)
                case .directGit(let direct, let addSource):
                    do {
                        let resolved = try await GitReleaseImport.resolveDirect(direct)
                        let trackedRepository = direct.repository.flatMap {
                            GitReleaseImport.isSaved($0) ? $0 : nil
                        } ?? resolved.repository
                        let track = addSource || GitReleaseImport.isSaved(trackedRepository)
                        if track { GitReleaseImport.saveSource(trackedRepository) }
                        let integrity = try await GitReleaseImport.resolveIntegrity(resolved.asset)
                        let context = GitReleaseImport.InstallContext(repository: trackedRepository,
                            release: resolved.release, asset: resolved.asset, trackSource: track, verifiedIntegrity: integrity)
                        await self.installFromUrl(urlStr: resolved.asset.browser_download_url.absoluteString, gitRelease: context)
                    } catch {
                        self.showError(GitReleaseImport.lookupMessage(error, provider: direct.provider))
                    }
                case .manifest(let input):
                    await self.installFromPlist(urlStr: input)
                case .gitSource(let repository, let release, let asset, let addSource):
                    do {
                        let canonical = release.repositoryURL.flatMap { try? GitReleaseImport.Repository($0) } ?? repository
                        let trackedRepository = GitReleaseImport.isSaved(repository) ? repository : canonical
                        if addSource { GitReleaseImport.saveSource(trackedRepository) }
                        let integrity = try await GitReleaseImport.resolveIntegrity(asset)
                        let context = GitReleaseImport.InstallContext(repository: trackedRepository, release: release,
                            asset: asset, trackSource: addSource, verifiedIntegrity: integrity)
                        await self.installFromUrl(urlStr: asset.browser_download_url.absoluteString, gitRelease: context)
                    } catch {
                        self.showError(GitReleaseImport.lookupMessage(error, provider: repository.provider))
                    }
                }
            }
        }
        presenter.present(sheet, animated: true)
    }

    func installFromPlist(urlStr: String) async {
        if installing {
            return
        }

        if sharedModel.multiLCStatus == 2 {
            showError("lc.appList.manageInPrimaryTip".loc)
            return
        }

        var plistUrlStr = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)

        if plistUrlStr.lowercased().hasPrefix("itms-services://") {
            if let urlComponents = URLComponents(string: plistUrlStr),
               let queryItems = urlComponents.queryItems,
               let urlParam = queryItems.first(where: { $0.name == "url" })?.value {
                plistUrlStr = urlParam
            } else {
                showError("lc.appList.plistInvalidError".loc)
                return
            }
        }

        guard let plistUrl = URL(string: plistUrlStr) else {
            showError("lc.appList.urlInvalidError".loc)
            return
        }

        do {
            let (data, _) = try await URLSession.shared.data(from: plistUrl)

            guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let items = plist["items"] as? [[String: Any]],
                  let firstItem = items.first,
                  let assets = firstItem["assets"] as? [[String: Any]] else {
                showError("lc.appList.plistParseError".loc)
                return
            }

            var ipaUrlStr: String?
            for asset in assets {
                if let kind = asset["kind"] as? String, kind == "software-package",
                   let url = asset["url"] as? String {
                    ipaUrlStr = url
                    break
                }
            }

            guard let ipaUrlStr else {
                showError("lc.appList.plistNoIpaError".loc)
                return
            }

            await installFromUrl(urlStr: ipaUrlStr)

        } catch {
            showError(error.localizedDescription)
        }
    }

    func installFromUrl(urlStr: String, gitRelease: GitReleaseImport.InstallContext? = nil) async {
        // ignore any install request if we are installing another app
        if installing {
            return
        }

        if sharedModel.multiLCStatus == 2 {
            showError("lc.appList.manageInPrimaryTip".loc)
            return
        }

        guard var installUrl = URL(string: urlStr) else {
            showError("lc.appList.urlInvalidError".loc)
            return
        }

        installing = true
        defer {
            installing = false
        }

        if installUrl.isFileURL {
            // install from local, we directly call local install method
            let fileExtension = installUrl.pathExtension.lowercased()
            if fileExtension != "ipa" && fileExtension != "tipa" {
                showError("lc.appList.urlFileIsNotIpaError".loc)
                return
            }

            let fm = FileManager.default
            var didStartAccessing = false
            if !fm.isReadableFile(atPath: installUrl.path),
               let bookmarkData = LCUtils.appGroupUserDefault.data(forKey: "LCLaunchExtensionFileBookmark") {
                do {
                    var isStale = false
                    let resolvedURL = try URL(
                        resolvingBookmarkData: bookmarkData,
                        options: URL.BookmarkResolutionOptions(rawValue: 1 << 10),
                        relativeTo: nil,
                        bookmarkDataIsStale: &isStale
                    )
                    installUrl = resolvedURL
                    didStartAccessing = resolvedURL.startAccessingSecurityScopedResource()
                } catch {
                    showError("Failed to resolve shared IPA bookmark: \(error.localizedDescription)")
                    return
                }
            }

            if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
                didStartAccessing = installUrl.startAccessingSecurityScopedResource()
            }

            if !fm.isReadableFile(atPath: installUrl.path) && !didStartAccessing {
                showError("lc.appList.ipaAccessError".loc)
                return
            }

            defer {
                if didStartAccessing {
                    installUrl.stopAccessingSecurityScopedResource()
                }
            }

            do {
                try await installIpaFile(installUrl)
            } catch {
                showError(error.localizedDescription)
            }

            do {
                // delete ipa if it's in inbox
                var shouldDelete = false
                if let documentsDirectory = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
                    let inboxURL = documentsDirectory.appendingPathComponent("Inbox")
                    shouldDelete = installUrl.deletingLastPathComponent().standardizedFileURL == inboxURL.standardizedFileURL
                }
                if shouldDelete {
                    try fm.removeItem(at: installUrl)
                }
            } catch {
                showError(error.localizedDescription)
            }
            return
        }

        var expectedSHA256: String?
        if let gitRelease {
            switch gitRelease.integrity.requirement {
            case .sha256(let hash):
                expectedSHA256 = hash
            case .invalid:
                showError("The release returned an invalid checksum. The IPA was not installed.".loc)
                return
            case .missing:
                let alert = UIAlertController(title: "No Checksum Available".loc,
                                              message: "The release didn’t provide a checksum for this IPA. Install it only if you trust the publisher.".loc,
                                              preferredStyle: .alert)
                guard await choose(alert, choices: [("Install Without Checksum".loc, .default, true)]) == true else { return }
            }
        }

        do {
            let fileManager = FileManager.default
            let staging = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: staging) }
            let destinationURL = staging.appendingPathComponent("package.ipa")

            try await downloadHelper.download(url: installUrl, to: destinationURL)
            guard !downloadHelper.cancelled else { return }
            if let expectedSHA256 {
                try await Task.detached(priority: .utility) {
                    try GitReleaseImport.Integrity.verify(file: destinationURL, expectedSHA256: expectedSHA256)
                }.value
            }
            try await installIpaFile(destinationURL, gitSource: gitRelease?.selection)
        } catch GitReleaseImport.Integrity.VerificationError.mismatch {
            showError("This IPA didn’t match the release checksum. Nothing was installed.".loc)
        } catch {
            showError(error.localizedDescription)
        }

    }

    func launchAppWithBundleId(bundleId : String, container : String?, urlStr: String? = nil, forceJIT: Bool? = nil) async {
        if bundleId == "" {
            return
        }
        var appFound : LCAppModel? = nil
        var isFoundAppLocked = false
        for app in sharedModel.apps {
            if app.appInfo.relativeBundlePath == bundleId {
                appFound = app
                if app.appInfo.isLocked {
                    isFoundAppLocked = true
                }
                break
            }
        }
        if appFound == nil && !LCUtils.appGroupUserDefault.bool(forKey: "LCStrictHiding") {
            for app in sharedModel.hiddenApps {
                if app.appInfo.relativeBundlePath == bundleId {
                    appFound = app
                    isFoundAppLocked = true
                    break
                }
            }
        }

        if appFound == nil && bundleId == "builtinSideStore" {
            appFound = LCAppModel(appInfo: BuiltInSideStoreAppInfo.shared, delegate: self)
        }

        if isFoundAppLocked && !sharedModel.isHiddenAppUnlocked {
            do {
                let result = try await LCUtils.authenticateUser()
                if !result {
                    return
                }
            } catch {
                showError(error.localizedDescription)
                return
            }
        }

        guard let appFound else {
            showError("lc.appList.appNotFoundError".loc)
            return
        }

        do {
            try await appFound.runApp(multitask: nil, containerFolderName: container, urlStr: urlStr, forceJIT: forceJIT)
        } catch {
            showError(error.localizedDescription)
        }

    }

    func jitLaunch(withPID pid: Int, withScript script: String? = nil, appName: String) async {
        await MainActor.run {
            let encodedData = script?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)

            if let jitEnabler = JITEnablerType(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCJITEnablerType")) {
                if jitEnabler == .StosDebug || jitEnabler == .StosDebugLC {
                    let encoded = encodedData.map { "&script=\($0)" } ?? ""
                    if jitEnabler == .StosDebugLC {
                        if sharedModel.apps.contains(where: { app in
                            return app.appInfo.urlSchemes().contains("stosdebug") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            if let url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&relaunchApp=false&forcePID=true\(encoded)") {
                                Task { await openWebView(urlString: url.absoluteString) }
                            }
                        } else {
                            showError("StosDebug is not found. Please install it first and switch it to shared app.")
                            return
                        }
                    } else {
                        if let url = URL(string: "stosdebug://enableJIT?bundleId=\(Bundle.main.bundleIdentifier!)&appName=\(appName)&pid=\(pid)&forcePID=true\(encoded)") {
                            UIApplication.shared.open(url)
                        }
                    }
                    return
                }

                let encoded = encodedData.map { "&script-data=\($0)" } ?? ""
                if let url = URL(string: "stikjit://enable-jit?bundle-id=\(Bundle.main.bundleIdentifier!)&pid=\(pid)\(encoded)") {
                    if jitEnabler == .StikJITLC {
                        if sharedModel.apps.contains(where: { app in
                            return app.appInfo.urlSchemes().contains("stikjit") &&
                            (sharedModel.multiLCStatus != 2 || app.appInfo.isShared)
                        }) {
                            Task { await openWebView(urlString: url.absoluteString) }
                        } else {
                            showError("StikDebug is not found. Please install it first and switch it to shared app.")
                            return
                        }
                    } else {
                        UIApplication.shared.open(url)
                    }
                }
            }
        }
    }

    func handleURL(url : URL) {
        if url.isFileURL {
            Task { await installFromUrl(urlStr: url.absoluteString) }
            return
        }

        if url.scheme == "sidestore" && UserDefaults.sideStoreExist() {
            UserDefaults.standard.setValue(url.absoluteString, forKey: "launchAppUrlScheme")
            LCUtils.openSideStore(delegate: self)
            return
        }

        if url.host == "open-web-page" || url.host == "open-url" {
            if let urlComponent = URLComponents(url: url, resolvingAgainstBaseURL: false), let queryItem = urlComponent.queryItems?.first {
                if queryItem.value?.isEmpty ?? true {
                    return
                }

                if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                   let decodedUrl = String(data: decodedData, encoding: .utf8) {
                    Task { await openWebView(urlString: decodedUrl) }
                }
            }
        } else if url.host == "livecontainer-launch" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var bundleId : String? = nil
                var containerName : String? = nil
                var forceJIT: Bool? = nil
                var urlStr: String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "bundle-name", let bundleId1 = queryItem.value {
                        bundleId = bundleId1
                    } else if queryItem.name == "container-folder-name", let containerName1 = queryItem.value {
                        containerName = containerName1
                    } else if queryItem.name == "jit", let forceJIT1 = queryItem.value {
                        if forceJIT1 == "true" {
                            forceJIT = true
                        } else if forceJIT1 == "false" {
                            forceJIT = false
                        }
                    } else if queryItem.name == "open-url" {
                        if let decodedData = Data(base64Encoded: queryItem.value ?? ""),
                           let decodedUrl = String(data: decodedData, encoding: .utf8) {
                            urlStr = decodedUrl
                        }
                    }
                }
                if let bundleId, bundleId != "ui"{
                    Task { await launchAppWithBundleId(bundleId: bundleId, container: containerName, urlStr: urlStr, forceJIT: forceJIT) }
                }
            }
        } else if url.host == "install" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var installUrl : String? = nil
                for queryItem in components.queryItems ?? [] {
                    if queryItem.name == "url", let installUrl1 = queryItem.value {
                        installUrl = installUrl1
                    }
                }
                if let installUrl {
                    Task { await installFromUrl(urlStr: installUrl) }
                }
            }
        }
    }

}
