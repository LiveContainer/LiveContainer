//
//  TabView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UIKit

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
    @StateObject private var addOnControllers = LCTabControllerStore()

    let pub = NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)
    
    var body: some View {
        TabView(selection: $sharedModel.selectedTab) {
            ForEach(sharedModel.visibleTabs) { tab in
                tabContent(tab)
                    .tabItem {
                        Label(tab.title, systemImage: tab.systemImage)
                    }
                    .badge(sharedModel.tabBadges[tab.id].map { Text(verbatim: $0) })
                    .tag(tab.id)
            }
        }
        .onAppear(perform: configureTitaniumTabBar)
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

    private func configureTitaniumTabBar() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterialDark)
        appearance.backgroundColor = LCTitaniumPalette.titanium.withAlphaComponent(0.82)
        appearance.shadowColor = UIColor.white.withAlphaComponent(0.08)

        var stacked = appearance.stackedLayoutAppearance
        stacked.normal.iconColor = LCTitaniumPalette.secondaryText
        stacked.normal.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.secondaryText]
        stacked.selected.iconColor = LCTitaniumPalette.highlight
        stacked.selected.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.highlight]
        appearance.stackedLayoutAppearance = stacked

        var inline = appearance.inlineLayoutAppearance
        inline.normal.iconColor = LCTitaniumPalette.secondaryText
        inline.normal.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.secondaryText]
        inline.selected.iconColor = LCTitaniumPalette.highlight
        inline.selected.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.highlight]
        appearance.inlineLayoutAppearance = inline

        var compactInline = appearance.compactInlineLayoutAppearance
        compactInline.normal.iconColor = LCTitaniumPalette.secondaryText
        compactInline.normal.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.secondaryText]
        compactInline.selected.iconColor = LCTitaniumPalette.highlight
        compactInline.selected.titleTextAttributes = [.foregroundColor: LCTitaniumPalette.highlight]
        appearance.compactInlineLayoutAppearance = compactInline

        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
        UITabBar.appearance().tintColor = LCTitaniumPalette.highlight
        UITabBar.appearance().unselectedItemTintColor = LCTitaniumPalette.secondaryText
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
