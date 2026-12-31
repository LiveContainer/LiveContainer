//
//  TabView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI

struct LCTabView: View {
    @State private var showHiddenAppsPage = false
    @State var errorShow = false
    @State var crashReportShow = false
    @State var errorInfo = ""
    
    @EnvironmentObject var sharedModel : SharedModel
    @EnvironmentObject var sceneDelegate: SceneDelegate
    @State var shouldToggleMainWindowOpen = false
    @Environment(\.scenePhase) var scenePhase
    @StateObject var downloadHelper = DownloadHelper()
    @ObservedObject private var runningApps = RunningAppsMenu.shared
    // A running app is opened by its tab, but the page behind it stays the one that was selected
    @State private var tappedRunningApp: String?
    @StateObject private var addOnControllers = LCTabControllerStore()

    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    
    var body: some View {
        TabView(selection: tabSelection) {
            ForEach(sharedModel.visibleTabs) { tab in
                tabContent(tab)
                    .tabItem {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .badge(sharedModel.tabBadges[tab.id].map { Text(verbatim: $0) })
                    .tag(tab.id)
            }
            if showsRunningAppsPage {
                RunningAppsPage()
                    .tabItem {
                        Label("lc.appBanner.multitask".loc, systemImage: "square.stack")
                    }
                    .badge(runningApps.items.count)
                    .tag(RunningAppsPage.tabID)
            }
            ForEach(showsRunningAppsPage ? [] : runningApps.items) { app in
                Color.clear
                    .tabItem {
                        Label {
                            Text(app.name)
                        } icon: {
                            if let icon = app.icon { Image(uiImage: icon) } else { Image(systemName: "app.fill") }
                        }
                    }
                    .tag(app.id)
            }
        }
        .onChange(of: sharedModel.selectedTab) { _ in runningApps.isPageSelected = false }
        .downloadAlert(helper: downloadHelper)
        .environmentObject(downloadHelper)
        .alert("lc.common.error".loc, isPresented: $errorShow){
            Button("lc.common.ok".loc, action: {
            })
            Button("lc.common.copy".loc, action: {
                copyError()
            })
        } message: {
            Text(errorInfo)
        }
        .sheet(isPresented: $showHiddenAppsPage) {
            LCAppListView()
                .downloadAlert(helper: downloadHelper)
                .environmentObject(downloadHelper)
        }
        .sheet(isPresented: $crashReportShow) {
            NavigationView {
                ScrollView {
                    Text(errorInfo)
                        .font(.system(size: 12).monospaced())
                        .fixedSize(horizontal: false, vertical: false)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if #available(iOS 16.0, *) {
                            if let log = UserDefaults.lcShared().url(forKey: "LC32BitTranslationLayerLogFile") {
                                ShareLink(item: log)
                            } else {
                                ShareLink(item: errorInfo)
                            }
                        } else {
                            Button("lc.common.copy".loc) {
                                copyError()
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("lc.common.ok".loc, action: {
                            crashReportShow = false
                        })
                    }
                }
                .navigationTitle("lc.common.error".loc)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            closeDuplicatedWindow()
            checkLastLaunchError()
            checkTeamId()
            checkAndSaveBundleId()
            checkGetTaskAllow()
            checkPrivateContainerBookmark()
        }
        .onReceive(pub) { out in
            if let scene1 = sceneDelegate.window?.windowScene, let scene2 = out.object as? UIWindowScene, scene1 == scene2 {
                if shouldToggleMainWindowOpen {
                    DataManager.shared.model.mainWindowOpened = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.InstallAppNotification)) { notification in
            if let info = notification.object as? [String: Any], let url = info["url"] as? URL {
                openAppsPage(.install(url))
            }
        }
        .onOpenURL { url in
            dispatchURL(url: url)
        }
    }
    
    // A tab bar has room for five tabs. The system would put the others on a page of its own, which can't open apps
    private var showsRunningAppsPage: Bool {
        !runningApps.items.isEmpty && sharedModel.visibleTabs.count + runningApps.items.count > 5
    }

    private var tabSelection: Binding<String> {
        Binding {
            if runningApps.isPageSelected && showsRunningAppsPage { return RunningAppsPage.tabID }
            return tappedRunningApp ?? sharedModel.selectedTab
        } set: { id in
            runningApps.isPageSelected = id == RunningAppsPage.tabID
            guard !runningApps.isPageSelected else { return }
            guard id.hasPrefix(RunningAppsMenu.Item.prefix) else {
                sharedModel.selectedTab = id
                return
            }
            tappedRunningApp = id
            DispatchQueue.main.async {
                tappedRunningApp = nil
                if #available(iOS 16.0, *) { runningApps.open(id) }
            }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: LCTab) -> some View {
        switch tab.id {
        case "apps":
            LCAppListView()
                .ignoresSafeArea(.container)
        case "tweaks":
            LCTweaksView()
        case "settings":
            LCSettingsView()
        default:
            if let item = tab.addOnItem {
                LCTabBarItemView(item: item, controllers: addOnControllers)
                    .ignoresSafeArea(.container)
            }
        }
    }

    func dispatchURL(url: URL) {
        if url.isFileURL || url.scheme?.lowercased() == "sidestore" {
            openAppsPage(.open(url))
            return
        }
        switch url.host?.lowercased() {
        case "livecontainer-launch", "install", "open-web-page", "open-url":
            openAppsPage(.open(url))
        case "certificate":
            sharedModel.selectedTab = "settings"
            sharedModel.settingsDeepLink = url
        default:
            LCUITweakHelper.handle(url)
        }
    }

    private func openAppsPage(_ request: SharedModel.AppRequest) {
        sharedModel.appRequest = request
        if sharedModel.tabLayout.isVisible("apps") {
            sharedModel.selectedTab = "apps"
        } else {
            showHiddenAppsPage = true
        }
    }

    func closeDuplicatedWindow() {
        if let session = sceneDelegate.window?.windowScene?.session, DataManager.shared.model.mainWindowOpened {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { e in
                print(e)
            }
        } else {
            shouldToggleMainWindowOpen = true
        }
        DataManager.shared.model.mainWindowOpened = true
    }
    
    func checkLastLaunchError() {
        var errorStr = UserDefaults.standard.string(forKey: "error")
        
        if errorStr == nil && UserDefaults.standard.bool(forKey: "SigningInProgress") {
            errorStr = "lc.signer.crashDuringSignErr".loc
            UserDefaults.standard.removeObject(forKey: "SigningInProgress")
        }
        
        guard let errorStr else {
            return
        }
        UserDefaults.standard.removeObject(forKey: "error")
        errorInfo = errorStr
        crashReportShow = true
    }
    
    func copyError() {
        UIPasteboard.general.string = errorInfo
    }
    
    func checkTeamId() {
        if let certificateTeamId = UserDefaults.standard.string(forKey: "LCCertificateTeamId") {
            if DataManager.shared.model.multiLCStatus != 2 {
                return
            }
            
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if certificateTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
            return
        }
        
        guard let currentTeamId = LCSharedUtils.teamIdentifier() else {
            print("Failed to determine team id.")
            return
        }
        
        if DataManager.shared.model.multiLCStatus == 2 {
            guard let primaryLCTeamId = Bundle.main.infoDictionary?["PrimaryLiveContainerTeamId"] as? String else {
                print("Unable to find PrimaryLiveContainerTeamId")
                return
            }
            if currentTeamId != primaryLCTeamId {
                errorInfo = "lc.settings.multiLC.teamIdMismatch".loc
                errorShow = true
                return
            }
        }
        UserDefaults.standard.set(currentTeamId, forKey: "LCCertificateTeamId")
    }
    
    func checkAndSaveBundleId() {
        if DataManager.shared.model.multiLCStatus == 2 {
            let scheme = UserDefaults.lcAppUrlScheme() ?? ""
            LCUtils.appGroupUserDefault.set(Bundle.main.bundleIdentifier, forKey: "LCBundleID.\(scheme)")
        }
        
        if UserDefaults.standard.bool(forKey: "LCBundleIdChecked") {
            return
        }
        
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "application-identifier" as CFString, nil), let appIdentifier = value.takeRetainedValue() as? String else {
            errorInfo = "Unable to determine application-identifier"
            errorShow = true
            return
        }
        
        guard let bundleId = Bundle.main.bundleIdentifier else {
            return
        }
        
        var correctBundleId = ""
        if appIdentifier.count > 11 {
            let startIndex = appIdentifier.index(appIdentifier.startIndex, offsetBy: 11)
            correctBundleId = String(appIdentifier[startIndex...])
        }
        
        if(bundleId != correctBundleId) {
            errorInfo = "lc.settings.bundleIdMismatch %@ %@".localizeWithFormat(bundleId, correctBundleId)
            errorShow = true
        }
        UserDefaults.standard.set(true, forKey: "LCBundleIdChecked")
    }
    
    func checkGetTaskAllow() {
        let task = SecTaskCreateFromSelf(nil)
        guard let value = SecTaskCopyValueForEntitlement(task, "get-task-allow" as CFString, nil), (value.takeRetainedValue() as? NSNumber)?.boolValue ?? false else {
            errorInfo = "lc.settings.notDevCert".loc
            errorShow = true
            return
        }
    }
    
    func checkPrivateContainerBookmark() {
        if sharedModel.multiLCStatus == 2 {
            return
        }
        if LCUtils.appGroupUserDefault.object(forKey: "LCLaunchExtensionPrivateDocBookmark") != nil {
            return
        }
        
        guard let bookmark = LCUtils.bookmark(for: LCPath.docPath) else {
            errorInfo = "Failed to create bookmark for Documents folder?"
            errorShow = true
            return
        }
        LCUtils.appGroupUserDefault.set(bookmark, forKey: "LCLaunchExtensionPrivateDocBookmark")
    }
}

// The running apps, when there are too many of them for the tab bar
struct RunningAppsPage: View {
    static let tabID = "running-apps"
    @ObservedObject private var runningApps = RunningAppsMenu.shared

    var body: some View {
        NavigationView {
            List(runningApps.items) { app in
                Button {
                    if #available(iOS 16.0, *) { runningApps.open(app.id) }
                } label: {
                    Label {
                        Text(app.name).foregroundColor(.primary)
                    } icon: {
                        if let icon = app.icon { Image(uiImage: icon) } else { Image(systemName: "app.fill") }
                    }
                }
            }
            .navigationTitle("lc.appBanner.multitask".loc)
        }
        .navigationViewStyle(.stack)
    }
}
