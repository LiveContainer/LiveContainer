//
//  MultitaskDockView.swift
//  LiveContainer
//
//  Created by boa-z on 2025/6/28.
//

import Foundation
import SwiftUI
import UIKit
import Combine

// MARK: - App Info Provider
class AppInfoProvider {
    
    static let shared = AppInfoProvider()
    
    private var infoCacheByUUID = [String: LCAppInfo]()
    private var infoCacheByName = [String: LCAppInfo]()
    private let cacheQueue = DispatchQueue(label: "com.livecontainer.appinfoprovider.cachequeue", attributes: .concurrent)
    
    private init() {}
    
    public func findAppInfo(appName: String, dataUUID: String) -> LCAppInfo? {
        if let appInfo = findAppInfoFromSharedModel(appName: appName, dataUUID: dataUUID) {
            return appInfo
        }
        if let appInfo = findAppInfo(byUUID: dataUUID) {
            return appInfo
        }
        return findAppInfo(byName: appName)
    }
    
    public func findAppInfo(byUUID dataUUID: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByUUID[dataUUID] }) {
            return cachedInfo
        }
        
        guard let appGroupPath = LCSharedUtils.appGroupPath()?.path else { return nil }
        
        let searchPaths = [
            "\(appGroupPath)/LiveContainer/Data/Application/\(dataUUID)/LCAppInfo.plist",
            "\(appGroupPath)/Containers/\(dataUUID)/LCAppInfo.plist",
            "\(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? "")/Data/Application/\(dataUUID)/LCAppInfo.plist"
        ]
        
        for path in searchPaths {
            if FileManager.default.fileExists(atPath: path),
               let appInfoDict = NSDictionary(contentsOfFile: path),
               let bundlePath = appInfoDict["bundlePath"] as? String,
               let appInfo = LCAppInfo(bundlePath: bundlePath) {
                
                cacheQueue.async(flags: .barrier) { self.infoCacheByUUID[dataUUID] = appInfo }
                return appInfo
            }
        }
        return nil
    }

    public func findAppInfo(byName appName: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByName[appName] }) {
            return cachedInfo
        }

        var searchPaths: [String] = []
        if let appGroupPath = LCSharedUtils.appGroupPath()?.path {
            searchPaths.append("\(appGroupPath)/LiveContainer/Applications")
        }
        if let docPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path {
            searchPaths.append("\(docPath)/Applications")
        }

        for appsPath in searchPaths {
            guard let appDirs = try? FileManager.default.contentsOfDirectory(atPath: appsPath) else { continue }
            
            for appDir in appDirs where appDir.hasSuffix(".app") {
                if let appInfo = LCAppInfo(bundlePath: "\(appsPath)/\(appDir)"), appInfo.displayName() == appName {
                    cacheQueue.async(flags: .barrier) { self.infoCacheByName[appName] = appInfo }
                    return appInfo
                }
            }
        }
        return nil
    }

    private func findAppInfoFromSharedModel(appName: String, dataUUID: String) -> LCAppInfo? {
        let allApps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        
        for appModel in allApps {
            if appModel.appInfo.containers.contains(where: { $0.folderName == dataUUID }) {
                return appModel.appInfo
            }
        }
        
        for appModel in allApps {
            if appModel.appInfo.displayName() == appName {
                return appModel.appInfo
            }
        }
        return nil
    }
    
    public func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.infoCacheByUUID.removeAll()
            self.infoCacheByName.removeAll()
        }
    }
}

// MARK: - App Model for Dock
@objc class DockAppModel: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    @objc let appName: String
    @objc let appUUID: String
    let appInfo: LCAppInfo?
    let view: UIView?
    
    @objc init(appName: String, appUUID: String, appInfo: LCAppInfo? = nil, view: UIView?) {
        self.appName = appName
        self.appUUID = appUUID
        self.appInfo = appInfo
        self.view = view
        super.init()
    }
}

// Whether a virtual window fills the screen, so the main window should hide the status bar.
// Kept apart from MultitaskDockManager, which must not be created before the first window exists
final class FullScreenStatusBarState: ObservableObject {
    static let shared = FullScreenStatusBarState()
    @Published var isHidden = false
}

private struct FullScreenStatusBar: ViewModifier {
    @ObservedObject var state = FullScreenStatusBarState.shared
    func body(content: Content) -> some View {
        content.statusBarHidden(state.isHidden)
    }
}

extension View {
    func hidesStatusBarForFullScreenApps() -> some View { modifier(FullScreenStatusBar()) }
}

// Tells the dock when the window's size or safe area has really changed
private final class DockLayoutObserverView: UIView {
    var onChange: (() -> Void)?
    private var lastSize = CGSize.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        onChange?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onChange?()
    }
}

// Catches swipes at the edge of the screen. Practically invisible, but a fully clear view gets no touches
private final class DockEdgeStripView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        alpha = 0.02
    }
    required init?(coder: NSCoder) { fatalError() }
}

// The running apps as items of LiveContainer's own tab bar, on devices where that bar is at the side.
// The dock would lie on top of it there. Kept apart from MultitaskDockManager for the same reason as above
final class RunningAppsMenu: ObservableObject {
    struct Item: Identifiable {
        static let prefix = "running-app."
        let id: String
        let name: String
        let icon: UIImage?
    }

    static let shared = RunningAppsMenu()
    @Published var items: [Item] = []
    // Whether the page that lists the running apps is selected
    @Published var isPageSelected = false

    @available(iOS 16.0, *)
    func open(_ id: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        MultitaskDockManager.shared.hideSideBar()
        _ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: String(id.dropFirst(Item.prefix.count)))
    }

    static func tabIcon(_ image: UIImage) -> UIImage {
        let size = CGSize(width: 28, height: 28)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            UIBezierPath(roundedRect: rect, cornerRadius: 6.5).addClip()
            image.draw(in: rect)
        }.withRenderingMode(.alwaysOriginal)
    }
}

// MARK: - MultitaskDockView Manager
@available(iOS 16.0, *)
@objc public class MultitaskDockManager: NSObject, ObservableObject {
    @objc public static let shared = MultitaskDockManager()
    
    @Published var apps: [DockAppModel] = []
    @Published var isVisible: Bool = false
    @Published @objc var isCollapsed: Bool = false
    @Published var isDockHidden: Bool = false
    @Published var settingsChanged: Bool = false

    // Where the dock belongs. Kept apart from its frame, so that hiding, collapsing and rotating don't move it
    private var isOnRightSide = true
    private var verticalPosition: CGFloat = 0.5

    // A maximized app gets the whole screen, without window bar and status bar, while the dock is out of the way
    @objc public var hidesWindowBar: Bool { isDockHidden || (isCollapsed && !usesSideBar) }
    // Some iPhones have the system's bars at the side of the screen. LiveContainer's own tab bar shows the running
    // apps there. An app that fills the screen covers that bar, so the dock then shows the same bar in the same place
    @Published private(set) var usesSideBar = false
    @objc public var windowBarOverlapsApps: Bool { usesSideBar }
    // Whether there are more icons than space, so that they scroll
    @Published private(set) var iconsOverflow = false

    // Whether a finger is moving the dock, which must then neither be laid out nor take taps
    private(set) var isDragging = false
    private var dragStartFrame = CGRect.zero

    private let layoutObserver = DockLayoutObserverView()
    private let leftEdgeStrip = DockEdgeStripView()
    private let rightEdgeStrip = DockEdgeStripView()
    private let edgeHandle = UIView()

    @objc public var windowHostingView = VirtualWindowsHostView()
    internal var hostingController: UIHostingController<AnyView>?

    public struct Constants {
        // MARK: - Layout & Sizing
        static let defaultDockWidth: CGFloat = 90.0
        static let minAdaptiveDockWidth: CGFloat = 50.0
        static let minAdaptiveIconSize: CGFloat = 10.0
        static let maxIconSize: CGFloat = 100.0
        static let minCollapsedHeight: CGFloat = 60.0
        static let minCollapsedButtonSize: CGFloat = 44.0
        static let maxCollapsedButtonSize: CGFloat = 80.0

        // MARK: - Side bar, with the measures of the system's own
        static let sideBarMinInset: CGFloat = 60.0
        static let sideBarWidth: CGFloat = 48.0
        static let sideBarCenter: CGFloat = 48.0
        static let sideBarItemHeight: CGFloat = 50.0
        static let sideBarPadding: CGFloat = 6.0
        static let sideBarWindowBarMargin: CGFloat = 52.0
        // What the system keeps free for the clock and the signal, from the end of the bar they are at
        static let sideBarClockPortrait: CGFloat = 174.0
        static let sideBarClockLandscape: CGFloat = 82.0
        static let sideBarMargin: CGFloat = 24.0

        // MARK: - Margins & Padding
        static let adaptiveWidthVerticalMargin: CGFloat = 20.0
        static let dockVerticalMargin: CGFloat = 30.0
        static let dockContentSpacing: CGFloat = 8.0
        static let dockVerticalPadding: CGFloat = 30.0
        // Extra padding is derived from dockVerticalPadding to match the SwiftUI layout exactly
        
        // MARK: - Ratios & Factors
        static let iconToWidthRatio: CGFloat = 0.75
        static let collapsedButtonToWidthRatio: CGFloat = 0.7
        static let maxHeightRatioOfAvailableArea: CGFloat = 0.85
        
        // MARK: - Animation & Interaction
        // How far past the screen edge the dock must be pushed to hide, as a part of its width
        static let hidePushRatio: CGFloat = 0.25
        // How far ahead a flick counts, in seconds
        static let flickProjection: CGFloat = 0.1
        static let edgeStripWidth: CGFloat = 14.0
        static let edgeFlickVelocity: CGFloat = 200.0
        static let edgeSwipeThreshold: CGFloat = 30.0
        
        static let standardAnimationDuration: TimeInterval = 0.3
        static let longAnimationDuration: TimeInterval = 0.4
        static let shortAnimationDuration1: TimeInterval = 0.15
        static let shortAnimationDuration2: TimeInterval = 0.1
        
        static let standardSpringDamping: CGFloat = 0.8
        static let showHideSpringDamping: CGFloat = 0.7
        static let standardSpringVelocity: CGFloat = 0.3
        static let showHideSpringVelocity: CGFloat = 0.5
        
        static let initialScale: CGFloat = 0.8
        static let bringToFrontScale: CGFloat = 1.02
    }
    
    // Original dock width from user settings (without auto-adjustment)
    private var originalDockWidth: CGFloat {
        let storedValue = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
        return storedValue > 0 ? CGFloat(storedValue) : Constants.defaultDockWidth
    }
    
    // Calculate adaptive dock width (auto-adjust when exceeding safe area)
    public var dockWidth: CGFloat {
        if usesSideBar { return Constants.sideBarWidth }
        guard !apps.isEmpty else { return originalDockWidth }
        
        let totalVerticalMargin = Constants.adaptiveWidthVerticalMargin * 2
        let availableHeight = self.safeAreaHeight - totalVerticalMargin
        
        let maxSafeHeight = availableHeight * Constants.maxHeightRatioOfAvailableArea
        
        let userWidth = originalDockWidth
        let iconSize = calculateIconSize(for: userWidth)
        let requiredHeight = expandedDockHeight(for: userWidth, iconSize: iconSize)
        
        if requiredHeight > maxSafeHeight && !apps.isEmpty {
            let buttonSize = calculateButtonSize(for: userWidth)
            let baseHeight = expandedDockBaseHeight(for: userWidth, buttonSize: buttonSize)
            let availableForIcons = maxSafeHeight - baseHeight
            let maxAllowedIconSize = availableForIcons / CGFloat(apps.count)
            
            let targetIconSize = max(Constants.minAdaptiveIconSize, maxAllowedIconSize)
            
            let targetWidth = targetIconSize / Constants.iconToWidthRatio
            
            return max(Constants.minAdaptiveDockWidth, targetWidth)
        }
        
        return userWidth
    }
    
    // Calculate icon size based on dock width
    private func calculateIconSize(for width: CGFloat) -> CGFloat {
        let iconSize = width * Constants.iconToWidthRatio
        return max(Constants.minAdaptiveIconSize, min(Constants.maxIconSize, iconSize))
    }

    private func calculateButtonSize(for width: CGFloat) -> CGFloat {
        let targetSize = width * Constants.collapsedButtonToWidthRatio
        return max(Constants.minCollapsedButtonSize, min(Constants.maxCollapsedButtonSize, targetSize))
    }

    private func expandedDockBaseHeight(for width: CGFloat, buttonSize: CGFloat) -> CGFloat {
        let spacingCount = max(self.apps.count + 1, 0)
        let totalSpacingHeight = CGFloat(spacingCount) * Constants.dockContentSpacing
        return Constants.dockVerticalPadding + buttonSize * 2 + totalSpacingHeight
    }

    private func expandedDockHeight(for width: CGFloat, iconSize: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        let baseHeight = expandedDockBaseHeight(for: width, buttonSize: buttonSize)
        let iconHeight = CGFloat(self.apps.count) * iconSize
        return baseHeight + iconHeight
    }

    private func collapsedDockHeight(for width: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        return Constants.dockVerticalPadding + buttonSize
    }
    

    // Calculate adaptive icon size
    public var adaptiveIconSize: CGFloat {
        return calculateIconSize(for: dockWidth)
    }

    public var keyWindow: UIWindow? {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
    }

    public var safeAreaInsets: UIEdgeInsets {
        if #available(iOS 11.0, *) {
            return keyWindow?.safeAreaInsets ?? .zero
        }
        return .zero
    }

    private var safeAreaHeight: CGFloat {
        keyWindow!.bounds.height - safeAreaInsets.top - safeAreaInsets.bottom
    }
    
    override init() {
        super.init()
        restoreDockState()
        keyWindow!.rootViewController!.view.subviews.first!.addSubview(self.windowHostingView)
        setupDockView()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: LCUtils.appGroupUserDefault
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @objc private func deviceOrientationDidChange() {
        DispatchQueue.main.async {
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc private func userDefaultsDidChange() {
        DispatchQueue.main.async {
            self.settingsChanged.toggle()
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    // The dock comes back the way it was left
    private func restoreDockState() {
        guard let state = LCUtils.appGroupUserDefault.dictionary(forKey: "LCDockState") else { return }
        isDockHidden = state["hidden"] as? Bool ?? false
        isCollapsed = state["collapsed"] as? Bool ?? false
        isOnRightSide = state["right"] as? Bool ?? true
        verticalPosition = state["position"] as? Double ?? 0.5
    }

    private func saveDockState() {
        LCUtils.appGroupUserDefault.set([
            "hidden": isDockHidden, "collapsed": isCollapsed, "right": isOnRightSide, "position": Double(verticalPosition)
        ] as [String: Any], forKey: "LCDockState")
    }

    private func setupDockView() {
        DispatchQueue.main.async {
            let dockView = AnyView(MultitaskDockSwiftView()
                .environmentObject(self))
            
            self.hostingController = UIHostingController(rootView: dockView)
            self.hostingController?.view.autoresizingMask = []
            if #available(iOS 16.4, *) {
                // The dock is placed by its frame, also inside the safe area's insets
                self.hostingController?.safeAreaRegions = []
            }
            self.hostingController?.view.backgroundColor = .clear
            self.setupDockGestures()
        }
    }

    private func updateDockFrame(animated: Bool = true) {
        guard let hostingController = hostingController, !isDragging else { return }

        updateSideBarState()
        let currentDockWidth = self.dockWidth
        let dockHeight = calculateTargetDockHeight(forWidth: currentDockWidth)
        let newFrame = CGRect(x: calculateTargetX(isDockHidden: isDockHidden || isReplacedByMenu, isOnRightSide: isOnRightSide, dockWidth: currentDockWidth),
                              y: calculateTargetY(dockHeight: dockHeight),
                              width: currentDockWidth, height: dockHeight)
        
        applyNewFrame(newFrame, for: hostingController, animated: animated)
        // Outside the screen it must not be found by VoiceOver either
        hostingController.view.accessibilityElementsHidden = isDockHidden || isReplacedByMenu
        updateEdgeStrips()
    }

    // MARK: - Frame Calculation Helpers

    private var isSystemBarOnRight: Bool {
        keyWindow?.windowScene?.interfaceOrientation != .landscapeRight
    }

    private var frontAppFillsScreen: Bool {
        let front = windowHostingView.subviews.last { !$0.isHidden }
        return (front?._viewDelegate() as? DecoratedAppSceneViewController)?.isMaximized ?? false
    }

    private func updateSideBarState() {
        // The inset goes away with the status bar, but the device stays the same
        if !usesSideBar && max(safeAreaInsets.left, safeAreaInsets.right) >= Constants.sideBarMinInset
            && UIDevice.current.userInterfaceIdiom == .phone && safeAreaInsets.left != safeAreaInsets.right {
            usesSideBar = true
        }
        if usesSideBar { isOnRightSide = isSystemBarOnRight }
        updateRunningAppsMenu()
        let overflow = usesSideBar && sideBarContentHeight > sideBarRange.upperBound - sideBarRange.lowerBound
        if iconsOverflow != overflow { iconsOverflow = overflow }
    }

    // Whether the running apps are in LiveContainer's own bar at the moment, so that the dock stays away
    private var isReplacedByMenu: Bool { usesSideBar && !frontAppFillsScreen }

    private func updateRunningAppsMenu() {
        let menu = RunningAppsMenu.shared
        let ids = usesSideBar ? apps.map { RunningAppsMenu.Item.prefix + $0.appUUID } : []
        guard menu.items.map(\.id) != ids else { return }
        let darkIcon = LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")
        menu.items = zip(ids, apps).map { id, app in
            RunningAppsMenu.Item(id: id, name: app.appName, icon: app.appInfo?.iconIsDarkIcon(darkIcon).map(RunningAppsMenu.tabIcon))
        }
    }

    private var sideBarContentHeight: CGFloat {
        CGFloat(DataManager.shared.model.visibleTabs.count + apps.count) * Constants.sideBarItemHeight + 2 * Constants.sideBarPadding
    }

    // Where the system's bars may be from top to bottom, clear of the clock and the signal. Those are at the same
    // corner of the device in both landscape orientations. Also stays clear of the buttons in the window bar
    private var sideBarRange: ClosedRange<CGFloat> {
        var top = Constants.sideBarMargin, bottom = Constants.sideBarMargin
        switch keyWindow!.windowScene?.interfaceOrientation {
        case .landscapeLeft: bottom = Constants.sideBarClockLandscape
        case .landscapeRight: top = Constants.sideBarClockLandscape
        default: top = Constants.sideBarClockPortrait
        }
        if LCUtils.appGroupUserDefault.bool(forKey: "LCMultitaskBottomWindowBar") {
            bottom = max(bottom, Constants.sideBarWindowBarMargin)
        } else {
            top = max(top, Constants.sideBarWindowBarMargin)
        }
        return top...max(top, keyWindow!.bounds.height - bottom)
    }

    // A tab in the bar over a full screen app: back to LiveContainer, on that page
    func openTab(_ id: String) {
        guard !isDragging else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        RunningAppsMenu.shared.isPageSelected = false
        DataManager.shared.model.selectedTab = id
        hideSideBar()
        minimizeAllWindows()
    }

    // The bar has done its job once something in it was chosen
    func hideSideBar() {
        guard usesSideBar, !isDockHidden else { return }
        isDockHidden = true
        saveDockState()
        notifyDockCollapseChanged()
        showEdgeHandle()
    }

    private func calculateTargetDockHeight(forWidth width: CGFloat) -> CGFloat {
        if usesSideBar {
            return min(sideBarRange.upperBound - sideBarRange.lowerBound, sideBarContentHeight)
        }
        if isCollapsed {
            let collapsedHeight = collapsedDockHeight(for: width)
            return max(Constants.minCollapsedHeight, collapsedHeight)
        } else {
            let currentIconSize = calculateIconSize(for: width)
            return expandedDockHeight(for: width, iconSize: currentIconSize)
        }
    }

    private func calculateTargetX(isDockHidden: Bool, isOnRightSide: Bool, dockWidth: CGFloat) -> CGFloat {
        let screenWidth = keyWindow!.bounds.width
        let orientation = keyWindow!.windowScene?.interfaceOrientation
        if usesSideBar && !isDockHidden {
            let margin = Constants.sideBarCenter - dockWidth / 2
            return isOnRightSide ? screenWidth - margin - dockWidth : margin
        }
        if isOnRightSide {
            if isDockHidden { return screenWidth }
            return screenWidth - dockWidth - (orientation == .landscapeLeft ? safeAreaInsets.right : 0)
        } else {
            if isDockHidden { return -dockWidth }
            return orientation == .landscapeRight ? safeAreaInsets.left : 0
        }
    }

    private func calculateTargetY(dockHeight: CGFloat) -> CGFloat {
        let screenHeight = keyWindow!.bounds.height
        if usesSideBar {
            return sideBarRange.upperBound - dockHeight
        }
        let minY = self.safeAreaInsets.top + Constants.dockVerticalMargin
        let maxY = screenHeight - self.safeAreaInsets.bottom - dockHeight - Constants.dockVerticalMargin
        return max(minY, min(maxY, verticalPosition * screenHeight - dockHeight / 2))
    }

    private func applyNewFrame(_ newFrame: CGRect, for hostingController: UIHostingController<AnyView>, animated: Bool) {
        if animated {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.standardSpringDamping,
                initialSpringVelocity: Constants.standardSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.frame = newFrame
            }
        } else {
            hostingController.view.frame = newFrame
        }
    }
    
    @objc public func addRunningApp(_ appName: String, appUUID: String, view: UIView?) {
        let appInfo = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
        addRunningAppWithInfo(appInfo, appUUID: appUUID, view: view)
    }
    
    @objc public func removeRunningApp(_ appUUID: String) {
        guard isDockEnabled() else { return }
        
        DispatchQueue.main.async {
            self.apps.removeAll { $0.appUUID == appUUID }
            self.updateRunningAppsMenu()
            self.refreshStatusBar()
            
            if self.apps.isEmpty {
                self.hideDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc public func showDock() {
        guard isDockEnabled() else { return }
        guard !isVisible, let hostingController = hostingController else { return }
        
        guard let keyWindow = self.keyWindow else { return }
        
        DispatchQueue.main.async {
            self.isVisible = true
            
            // If not already in view hierarchy, add it
            if hostingController.view.superview == nil {
                self.layoutObserver.frame = keyWindow.bounds
                keyWindow.addSubview(self.layoutObserver)
                keyWindow.addSubview(self.leftEdgeStrip)
                keyWindow.addSubview(self.rightEdgeStrip)
                keyWindow.addSubview(self.edgeHandle)
                keyWindow.addSubview(hostingController.view)
            }
            
            self.updateDockFrame(animated: false)
            if self.isDockHidden { self.showEdgeHandle() }
            
            hostingController.view.alpha = 0
            let initialScale = Constants.initialScale
            hostingController.view.transform = CGAffineTransform(scaleX: initialScale, y: initialScale)
            
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 1
                hostingController.view.transform = .identity
            }
        }
    }
    
    @objc public func hideDock() {
        guard isVisible, let hostingController = hostingController else { return }
        
        DispatchQueue.main.async {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 0
                let finalScale = Constants.initialScale
                hostingController.view.transform = CGAffineTransform(scaleX: finalScale, y: finalScale)
            } completion: { _ in
                self.isVisible = false
                self.updateEdgeStrips()
                hostingController.view.transform = .identity
            }
        }
    }

    // MARK: - Moving, hiding and revealing the dock

    private func setupDockGestures() {
        // SwiftUI still gets the touches, so its press effects end as usual; its actions check isDragging
        let dockPan = UIPanGestureRecognizer(target: self, action: #selector(handleDockPan(_:)))
        dockPan.cancelsTouchesInView = false
        dockPan.delegate = self
        hostingController?.view.addGestureRecognizer(dockPan)

        for strip in [leftEdgeStrip, rightEdgeStrip] {
            strip.isHidden = true
            strip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:))))
            strip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleEdgeTap(_:))))
        }

        edgeHandle.backgroundColor = UIColor(white: 1, alpha: 0.4)
        edgeHandle.layer.cornerRadius = 2.5
        edgeHandle.layer.shadowOpacity = 0.5
        edgeHandle.layer.shadowRadius = 2
        edgeHandle.layer.shadowOffset = .zero
        edgeHandle.isUserInteractionEnabled = false
        edgeHandle.alpha = 0

        layoutObserver.onChange = { [weak self] in
            guard let self, self.isVisible else { return }
            self.updateDockFrame(animated: false)
        }
    }

    // The dock follows the finger. Pushed past an edge it hides there, otherwise it goes to the nearest side
    @objc private func handleDockPan(_ gesture: UIPanGestureRecognizer) {
        guard let window = keyWindow, let dock = hostingController?.view else { return }
        switch gesture.state {
        case .began:
            isDragging = true
            dragStartFrame = dock.frame
        case .changed:
            let translation = gesture.translation(in: window)
            // The side bar has a fixed place, it can only be pushed out of the screen
            dock.frame = usesSideBar
                ? dragStartFrame.offsetBy(dx: isOnRightSide ? max(0, translation.x) : min(0, translation.x), dy: 0)
                : dragStartFrame.offsetBy(dx: translation.x, dy: translation.y)
        case .ended:
            let velocity = gesture.velocity(in: window)
            let toRight = usesSideBar ? isOnRightSide : dock.frame.midX > window.bounds.width / 2
            var x = dock.frame.minX
            // A flick may only hide the dock at the side it was on, so a throw across the screen just moves it
            if toRight == isOnRightSide && abs(velocity.x) > abs(velocity.y) {
                x += velocity.x * Constants.flickProjection
            }
            let shownX = calculateTargetX(isDockHidden: false, isOnRightSide: toRight, dockWidth: dock.frame.width)
            let pushed = toRight ? x - shownX : shownX - x
            isOnRightSide = toRight
            verticalPosition = dock.frame.midY / window.bounds.height
            endDragging(hidden: pushed > max(20, dock.frame.width * Constants.hidePushRatio))
        case .cancelled, .failed:
            endDragging(hidden: isDockHidden)
        default: break
        }
    }

    // Pulls the hidden dock out from either edge, at the height of the finger
    @objc private func handleEdgePan(_ gesture: UIPanGestureRecognizer) {
        guard isDockHidden, let window = keyWindow, let dock = hostingController?.view else { return }
        let fromRight = gesture.view === rightEdgeStrip
        // The side bar has one place, so from the other edge it can't follow the finger
        let follows = !usesSideBar || fromRight == isOnRightSide
        let hiddenX = calculateTargetX(isDockHidden: true, isOnRightSide: fromRight, dockWidth: dock.frame.width)
        let shownX = calculateTargetX(isDockHidden: false, isOnRightSide: fromRight, dockWidth: dock.frame.width)
        let translation = gesture.translation(in: window).x
        switch gesture.state {
        case .began, .changed:
            if gesture.state == .began {
                isDragging = true
                if follows { isOnRightSide = fromRight }
                verticalPosition = gesture.location(in: window).y / window.bounds.height
                edgeHandle.layer.removeAllAnimations()
                edgeHandle.alpha = 0
            }
            guard follows else { return }
            let x = hiddenX + translation
            dock.frame.origin = CGPoint(x: fromRight ? min(hiddenX, max(shownX, x)) : max(hiddenX, min(shownX, x)),
                                        y: calculateTargetY(dockHeight: dock.frame.height))
        case .ended:
            let direction: CGFloat = fromRight ? -1 : 1
            let pulled = translation * direction > Constants.edgeSwipeThreshold
            let flicked = gesture.velocity(in: window).x * direction > Constants.edgeFlickVelocity
            endDragging(hidden: !(pulled || flicked))
        case .cancelled, .failed:
            endDragging(hidden: true)
        default: break
        }
    }

    @objc private func handleEdgeTap(_ gesture: UITapGestureRecognizer) {
        showEdgeHandle()
    }

    private func endDragging(hidden: Bool) {
        let changed = hidden != isDockHidden
        isDockHidden = hidden
        isDragging = false
        if changed { notifyDockCollapseChanged() } else { updateDockFrame() }
        saveDockState()
        // The same touch is still being handled by the buttons in the dock
        isDragging = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Constants.shortAnimationDuration2) {
            self.isDragging = false
            self.updateDockFrame()
        }
        if hidden { showEdgeHandle() }
        if changed {
            UIImpactFeedbackGenerator(style: hidden ? .medium : .light).impactOccurred()
        }
    }

    // A full screen app gets the touches on it directly, so the edges need views of our own to be swiped
    private func updateEdgeStrips() {
        guard let window = keyWindow else { return }
        let isActive = isVisible && isDockHidden && !isReplacedByMenu
        let width = Constants.edgeStripWidth
        leftEdgeStrip.frame = CGRect(x: 0, y: 0, width: width, height: window.bounds.height)
        rightEdgeStrip.frame = CGRect(x: window.bounds.width - width, y: 0, width: width, height: window.bounds.height)
        leftEdgeStrip.isHidden = !isActive
        rightEdgeStrip.isHidden = !isActive
        edgeHandle.isHidden = !isActive
        let size = CGSize(width: 5, height: 48)
        let y = usesSideBar ? (sideBarRange.lowerBound + sideBarRange.upperBound - size.height) / 2 : calculateTargetY(dockHeight: size.height)
        edgeHandle.frame = CGRect(x: isOnRightSide ? window.bounds.width - size.width - 3 : 3, y: y, width: size.width, height: size.height)
    }

    // Shows where the dock went. With "Hide Collapsed Dock" the handle fades out again
    private func showEdgeHandle() {
        edgeHandle.layer.removeAllAnimations()
        edgeHandle.alpha = 1
        guard LCUtils.appGroupUserDefault.bool(forKey: "LCHideCollapsedDock") else { return }
        UIView.animate(withDuration: Constants.longAnimationDuration, delay: 1.5, options: .allowUserInteraction) {
            self.edgeHandle.alpha = 0
        }
    }
    
    @objc public func refreshStatusBar() {
        DispatchQueue.main.async {
            let hides = self.hidesWindowBar && self.frontAppFillsScreen
            if self.isVisible { self.updateDockFrame() }
            let state = FullScreenStatusBarState.shared
            if state.isHidden != hides { state.isHidden = hides }
        }
    }
    
    // Find and bring corresponding multitask view to front
    func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil) -> Bool {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            return false
        }

        for window in windowScene.windows {
            if let targetView = findMultitaskView(in: window, withUUID: uuid) {
                passURLSchemeToView(targetView)
                animateViewAppearance(targetView, from: center, in: window)
                refreshStatusBar()
                return true
            }
        }
        
        return false
    }

    private func passURLSchemeToView(_ view: UIView) {
        if let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            if let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController {
                decoratedVC.appSceneVC.openURLScheme(launchUrl)
            }
        }
    }

    private func animateViewAppearance(_ view: UIView, from center: CGPoint?, in window: UIWindow) {
        let isHidden = view.isHidden || view.alpha < 0.1
        let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController
        let isMaximized = decoratedVC?.isMaximized ?? false
        
        // when a fullscreen multitask app is brought to front, optionally hide other windows
        if UserDefaults.lcShared().bool(forKey: "LCMaxOneAppOnStage") && isMaximized {
            MultitaskDockManager.shared.minimizeAllWindows(except: decoratedVC)
        }
        
        if isHidden {
            view.layer.removeAllAnimations()
            view.isHidden = true
            view.transform = .identity
            let origFrame = view.frame
            let pipManager = PiPManager.shared!
            if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                pipManager.stopPiP()
            } else {
                view.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                view.isHidden = false
                let smaller = min(view.frame.size.width, view.frame.size.height)
                view.frame.size = CGSize(width: smaller, height: smaller)
                if let center { view.center = center }
            }
            
            self.bringViewToFront(view, in: window)
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: 1.0,
                initialSpringVelocity: 0,
                options: .curveEaseInOut,
                animations: {
                    view.alpha = 1.0
                    view.transform = .identity
                    view.frame = origFrame
                }
            )
        } else {
            bringViewToFront(view, in: window)
            
            UIView.animate(withDuration: Constants.shortAnimationDuration1, animations: {
                let scale = Constants.bringToFrontScale
                view.transform = CGAffineTransform(scaleX: scale, y: scale)
            }) { _ in
                UIView.animate(withDuration: Constants.shortAnimationDuration2) {
                    view.transform = .identity
                }
            }
        }
    }

    private func bringViewToFront(_ view: UIView, in window: UIWindow) {
        if let superview = view.superview {
            superview.bringSubviewToFront(view)
        }
        if let windowSuperview = window.superview {
            windowSuperview.bringSubviewToFront(window)
        }
    }
    
    // Recursively find multitask view
    private func findMultitaskView(in view: UIView, withUUID uuid: String) -> UIView? {
        apps.first { $0.appUUID == uuid }?.view
    }
    
    // Get view's dataUUID property through reflection
    private func getDataUUID(from view: UIView) -> String? {
        let mirror = Mirror(reflecting: view)
        
        if let child = (mirror.children.first { $0.label == "dataUUID" })?.value as? String {
            return child
        }
        
        if view.responds(to: NSSelectorFromString("dataUUID")) {
            return view.value(forKey: "dataUUID") as? String
        }
        
        return nil
    }
    
    @objc public func addRunningAppWithInfo(_ appInfo: LCAppInfo?, appUUID: String, view: UIView?) {
        guard isDockEnabled() else { return }
        
        if apps.contains(where: { $0.appUUID == appUUID }) {
            return
        }
        
        let appName = appInfo?.displayName() ?? "Unknown App"
        let appModel = DockAppModel(appName: appName, appUUID: appUUID, appInfo: appInfo, view: view)
        
        DispatchQueue.main.async {
            self.apps.append(appModel)
            
            if self.apps.count == 1 {
                self.showDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc public func minimizeAllWindows(except: DecoratedAppSceneViewController? = nil) {
        DispatchQueue.main.async {
            self.apps.forEach { app in
                if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                   vc != except {
                    app.view?.layer.removeAllAnimations()
                    vc.minimizeWindow()
                }
            }
        }
    }
    
    @objc public func toggleDockCollapse() {
        guard !isDragging else { return }
        DispatchQueue.main.async {
            self.isCollapsed.toggle()
            self.saveDockState()
            self.updateDockFrame()
            self.notifyDockCollapseChanged()
        }
    }
    
    @objc public func notifyDockCollapseChanged() {
        self.updateDockFrame()
        // find fullscreen apps and hide its UINavigationBar
        self.apps.forEach { app in
            if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController, vc.isMaximized {
                vc.updateVerticalConstraints()
            }
        }
    }
    
    // MARK: - Multitask Mode Check
    private func isDockEnabled() -> Bool {
        let multitaskMode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return multitaskMode == .virtualWindow
    }
}

@available(iOS 16.0, *)
extension MultitaskDockManager: UIGestureRecognizerDelegate {
    // Up and down scrolls the icons when there are too many of them, sideways always moves the dock
    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard iconsOverflow, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        return abs(velocity.x) > abs(velocity.y)
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

// MARK: - SwiftUI Dock View
@available(iOS 16.0, *)
public struct MultitaskDockSwiftView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    // Calculate dynamic padding based on user settings
    private var dynamicPadding: CGFloat {
        let basePadding: CGFloat = 4
        let extraPadding = (dockManager.dockWidth - MultitaskDockManager.Constants.defaultDockWidth) * 0.2
        return max(basePadding, basePadding + extraPadding)
    }
    
    public var body: some View {
        if dockManager.usesSideBar {
            SideBarDockView()
        } else {
            floatingDock
        }
    }

    private var floatingDock: some View {
        GeometryReader { g in
            VStack(spacing: 8) {
                if dockManager.isCollapsed {
                    CollapsedDockView()
                        .onTapGesture {
                            dockManager.toggleDockCollapse()
                        }
                } else {
                    VStack(spacing: 8) {
                        CollapseButtonView()
                            .onTapGesture {
                                dockManager.toggleDockCollapse()
                            }
                        
                        MinimizeAllButtonView()
                            .onTapGesture {
                                guard !dockManager.isDragging else { return }
                                dockManager.minimizeAllWindows()
                            }
                        
                        ForEach(dockManager.apps) { app in
                            AppIconView(app: app)
                        }
                    }
                }
            }
            .padding(dynamicPadding)
            .modifier { content in
                if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                    content.glassEffect(.regular, in: .rect(cornerRadius: 15))
                } else {
                    content.background(
                        RoundedRectangle(cornerRadius: 15)
                            .fill(Color.black.opacity(0.7))
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(Color.white.opacity(0.3), lineWidth: 1)
                            )
                    )
                }
            }
            .opacity(0.55)
            .scaleEffect(dockManager.isVisible ? 1.0 : 0.8)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }

        .ignoresSafeArea()
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isCollapsed)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.dockWidth)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.settingsChanged)
    }
    
    public init() {}
}

// MARK: - Side Bar Dock View
// The dock in the form of the system's side bar: the apps scroll if they must, the controls stay
@available(iOS 16.0, *)
struct SideBarDockView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @ObservedObject private var model = DataManager.shared.model
    @ObservedObject private var runningApps = RunningAppsMenu.shared

    private typealias Constants = MultitaskDockManager.Constants

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(model.visibleTabs) { tab in
                    item(tab.title) {
                        Image(systemName: tab.systemImage).font(.system(size: 20, weight: .medium))
                    } action: {
                        dockManager.openTab(tab.id)
                    }
                }
                ForEach(runningApps.items) { app in
                    item(app.name) {
                        if let icon = app.icon { Image(uiImage: icon) } else { Image(systemName: "app.fill").font(.system(size: 20)) }
                    } action: {
                        runningApps.open(app.id)
                    }
                }
            }
            .padding(.vertical, Constants.sideBarPadding)
        }
        .scrollDisabled(!dockManager.iconsOverflow)
        .defaultScrollAnchor(.bottom, when: dockManager.iconsOverflow)
        .frame(width: Constants.sideBarWidth)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
        .opacity(0.8)
        .ignoresSafeArea()
    }

    private func item<Icon: View>(_ name: String, @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        icon()
            .foregroundStyle(.primary)
            .frame(width: Constants.sideBarWidth, height: Constants.sideBarItemHeight)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !dockManager.isDragging else { return }
                action()
            }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
    }
}

private extension View {
    // With more items than space, start at the running apps, which are last
    @ViewBuilder
    func defaultScrollAnchor(_ anchor: UnitPoint, when condition: Bool) -> some View {
        if #available(iOS 17.0, *) { defaultScrollAnchor(condition ? anchor : nil) } else { self }
    }
}

// MARK: - Collapsed Dock View
@available(iOS 16.0, *)
struct CollapsedDockView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color.blue.opacity(0.8),
                            Color.blue.opacity(0.6)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "chevron.up")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .bold))
            .shadow(color: .black.opacity(0.3), radius: 1, x: 0, y: 1)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.3), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.adaptiveIconSize)
    }
}

// MARK: - Collapse Button View
@available(iOS 16.0, *)
struct CollapseButtonView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)  
                .fill(Color.gray.opacity(0.8))
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "chevron.down")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .semibold))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)  
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.adaptiveIconSize)
    }
}

// MARK: - Minimize All Button View
@available(iOS 16.0, *)
struct MinimizeAllButtonView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.8))
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "rectangle.stack.badge.minus")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .semibold))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
    }
}

// MARK: - Icon Cache Manager
class IconCacheManager {
    static let shared = IconCacheManager()
    private var cache: [String: UIImage] = [:]
    private let cacheQueue = DispatchQueue(label: "icon.cache.queue", attributes: .concurrent)
    
    private init() {}
    
    func getIcon(for key: String) -> UIImage? {
        return cacheQueue.sync {
            return cache[key]
        }
    }
    
    func setIcon(_ icon: UIImage, for key: String) {
        cacheQueue.async(flags: .barrier) {
            self.cache[key] = icon
        }
    }
    
    func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.cache.removeAll()
        }
    }
}
// MARK: - App Icon View
@available(iOS 16.0, *)
struct AppIconView: View {
    let app: DockAppModel
    @State private var isPressed = false
    @State private var appIcon: UIImage?
    @State private var isLoading = true
    @EnvironmentObject var dockManager: MultitaskDockManager
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    
    private var iconSize: CGFloat {
        return dockManager.adaptiveIconSize
    }
    
    var body: some View {
        Group {
            if isLoading && appIcon == nil {
                LoadingIconView()
            } else if let icon = appIcon {
                IconImageView(icon: icon)
            } else {
                RoundedRectangle(cornerRadius: 16)
                .fill(Color.gray.opacity(0.3))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 3)
        .scaleEffect(isPressed ? 1.15 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: isPressed)
        .animation(.easeInOut(duration: MultitaskDockManager.Constants.standardAnimationDuration), value: dockManager.settingsChanged)
        .onAppear {
            loadAppIcon()
        }
        .contentShape(Rectangle())
        .onPressGesture(
            onPress: {
                isPressed = true
            },
            onRelease: { location in
                isPressed = false
                open(from: location)
            }
        )
    }
    
    private func open(from location: CGPoint) {
        guard !dockManager.isDragging else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID, from: location)
    }
    
    private func loadAppIcon() {
        let cacheKey = "\(app.appName)_\(app.appUUID)"
        
        if let cachedIcon = IconCacheManager.shared.getIcon(for: cacheKey) {
            self.appIcon = cachedIcon
            self.isLoading = false
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async {
            var finalIcon: UIImage?
            
            if let appInfo = self.app.appInfo {
                finalIcon = appInfo.iconIsDarkIcon(darkModeIcon)
            } else {
                if let foundAppInfo = AppInfoProvider.shared.findAppInfo(appName: self.app.appName, dataUUID: self.app.appUUID) {
                    finalIcon = foundAppInfo.iconIsDarkIcon(darkModeIcon)
                }
            }
            
            DispatchQueue.main.async {
                self.isLoading = false
                if let icon = finalIcon {
                    self.appIcon = icon
                    IconCacheManager.shared.setIcon(icon, for: cacheKey)
                }
            }
        }
    }
}

// MARK: - Press Gesture Helper
extension View {
    func onPressGesture(onPress: @escaping () -> Void, onRelease: @escaping (_ location: CGPoint) -> Void) -> some View {
        self.simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if value.translation == CGSize.zero {
                        onPress()
                    }
                }
                .onEnded { value in
                    onRelease(value.startLocation)
                }
        )
    }
}

// MARK: - Loading Icon View
struct LoadingIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.3))
            
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.2)
        }
    }
}
