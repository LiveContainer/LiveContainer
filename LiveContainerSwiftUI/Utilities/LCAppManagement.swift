import Foundation


extension LCAppModel {

    @MainActor
    @objc
    func runFromObjectiveC(multitask: NSNumber?, containerFolderName: String?, bundleIdOverride: String?,
                           urlStr: String?, forceJIT: NSNumber?, completionHandler: @escaping (Error?) -> Void) {
        Task {
            do {
                try await runApp(multitask: multitask?.boolValue, containerFolderName: containerFolderName,
                                 bundleIdOverride: bundleIdOverride, urlStr: urlStr, forceJIT: forceJIT?.boolValue)
                completionHandler(nil)
            } catch {
                completionHandler(error)
            }
        }
    }
}

extension SharedModel {
    @MainActor
    func updateVisibility(of app: LCAppModel) {
        guard apps.contains(app) || hiddenApps.contains(app) else { return }
        if app.uiIsHidden {
            apps.removeAll { $0 === app }
            if !hiddenApps.contains(app) { hiddenApps.append(app) }
        } else {
            hiddenApps.removeAll { $0 === app }
            if !apps.contains(app) { apps.append(app) }
        }
        refreshAppIndexes()
    }

    @MainActor
    func refreshAppIndexes() {
        arm32EmuApps = (apps + hiddenApps).filter(\.uiIs32bitEmulator)
        if multiLCStatus == 0 {
            let schemes = Set(apps.flatMap { $0.appInfo.urlSchemes() as? [String] ?? [] })
            UserDefaults.lcShared().set(Array(schemes), forKey: "LCGuestURLSchemes")
        }
        NotificationCenter.default.post(name: .LCUIAppListDidChange, object: nil)
    }
}

@MainActor
extension LCUITweakHelper {
    @objc
    public static func apps() -> [LCAppModel] {
        let model = DataManager.shared.model
        return DataManager.shared.model.apps
    }
    
    @objc
    public static func hiddenApps() -> [LCAppModel] {
        return DataManager.shared.model.hiddenApps
    }
    
    @objc
    public static func arm32EmuApps() -> [LCAppModel] {
        return DataManager.shared.model.arm32EmuApps
    }
    
    // note on calling these 3 api: You are fully responsible for installing(signing) the app and seting up the LCAppModel right.
    // Call these 3 apis to make the app be (un)registered lc-wide so other part of lc can handle the app correctly
    public static func addApp(_ app: LCAppModel) {
        if app.uiIsHidden {
            DataManager.shared.model.hiddenApps.append(app)
        } else {
            DataManager.shared.model.apps.append(app)
        }
        DataManager.shared.model.refreshAppIndexes()
    }

    public static func removeApp(_ app: LCAppModel) {
        DataManager.shared.model.apps.removeAll { $0 === app }
        DataManager.shared.model.hiddenApps.removeAll { $0 === app }
        DataManager.shared.model.refreshAppIndexes()
    }
    
    public static func updateVisibility(_ app: LCAppModel) {
        DataManager.shared.model.updateVisibility(of: app)
        DataManager.shared.model.refreshAppIndexes()
    }

}
