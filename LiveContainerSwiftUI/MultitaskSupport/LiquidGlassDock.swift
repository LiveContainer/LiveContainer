//
//  LiquidGlassDock.swift
//  LiveContainer
//
//  The virtual-window multitask dock drawn as Liquid Glass side keys, ported
//  from Andarium's side keys (Kernarium: Andarium/Shared/SideKeys.swift).
//
//  Closed, the dock is a pair of slim glass keys on the screen edge, as tall
//  and as far apart as the open Close and Minimize All keys. Tapped, they
//  widen in place into those keys, part of a small glass group: Close and Minimize All on
//  the edge, the running apps in the column beside them. A drag moves the
//  closed keys up and down the edge and across to the other edge. While the
//  keys are open, a touch anywhere else reaches the app under it as it would
//  with the keys closed, and closes them.
//
//  Everything lives in this file so that MultitaskDockView.swift (upstream)
//  only needs a few one-line hooks: `showDock` and `hideDock` route here, and
//  a settings change can swap between this dock and the classic one.
//  Open/closed is the manager's own `isCollapsed` (closed == collapsed), so
//  maximized windows hide their window bar while the keys are closed, exactly
//  as they do with the classic dock collapsed.
//

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// MARK: - Settings keys

enum LCGlassDockDefaults {
    /// Whether the dock is drawn as glass side keys (default) or as the classic dock.
    static let enabled = "LCGlassDock"
    /// Whether a touch on an app closes the open keys (default on, as in Andarium).
    static let closeOnTouch = "LCGlassDockCloseOnTouch"
    /// The edge the keys are on.
    static let leading = "LCGlassDockLeading"
    /// Where along the edge the keys are, as a fraction of the height.
    static let fraction = "LCGlassDockFraction"

    static var isEnabled: Bool {
        LCUtils.appGroupUserDefault.object(forKey: enabled) as? Bool ?? true
    }

    static var closesOnTouch: Bool {
        LCUtils.appGroupUserDefault.object(forKey: closeOnTouch) as? Bool ?? true
    }
}

/// A localized string with an English fallback, so the glass dock adds no
/// keys to Localizable.xcstrings (which upstream edits often).
private func glassDockLoc(_ key: String, _ english: String) -> String {
    let value = key.loc
    return value == key ? english : value
}

// MARK: - Manager hooks

@available(iOS 16.0, *)
extension MultitaskDockManager {
    /// Called by `showDock()` when the glass dock is the chosen style.
    func showGlassDock() {
        LCGlassDockController.shared.present(dock: self)
    }

    /// Called first by `hideDock()`. Returns whether the glass dock was the one
    /// on screen (and so has been hidden).
    func hideGlassDockIfPresented() -> Bool {
        let glass = LCGlassDockController.shared
        guard glass.isPresented else { return false }
        DispatchQueue.main.async { glass.dismiss(animated: true) }
        return true
    }

    /// Called on every settings change: swaps the classic dock and the glass
    /// keys while apps are running, when the style was changed in Settings.
    func glassDockStyleMayHaveChanged() {
        guard isVisible else { return }
        let glass = LCGlassDockController.shared
        guard glass.isPresented != LCGlassDockDefaults.isEnabled else { return }
        if glass.isPresented {
            glass.dismiss(animated: false)
        } else {
            hostingController?.view.layer.removeAllAnimations()
            hostingController?.view.removeFromSuperview()
        }
        isVisible = false
        showDock()
    }
}

// MARK: - Controller

/// Owns the glass keys' window overlay, their place on the edge, and the
/// touch watcher that closes them.
@available(iOS 16.0, *)
final class LCGlassDockController: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    static let shared = LCGlassDockController()

    /// How the keys open and close (Andarium: `.spring(duration: 0.36, bounce: 0.22)`).
    static let motion = Animation.spring(response: 0.36, dampingFraction: 0.78)
    /// How the keys move to the other edge (SwiftUI's `.snappy`).
    static let snappy = Animation.spring(response: 0.5, dampingFraction: 0.85)

    weak var dock: MultitaskDockManager?

    /// Whether the keys are on the left edge.
    @Published var leading: Bool
    /// Where the keys are along the edge, as a fraction of the height.
    @Published var fraction: CGFloat

    /// The rect, in window coordinates, where the keys take touches. Every
    /// other touch passes through the overlay to the apps under it.
    var interactiveRect: CGRect = .null

    private(set) var isPresented = false
    private var container: LCGlassDockContainerView?
    private var hostingController: UIHostingController<AnyView>?
    private var touchWatcher: LCGlassDockTouchWatcher?
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    private override init() {
        let defaults = LCUtils.appGroupUserDefault
        leading = defaults.bool(forKey: LCGlassDockDefaults.leading)
        let stored = defaults.double(forKey: LCGlassDockDefaults.fraction)
        fraction = stored > 0 ? min(max(0.1, CGFloat(stored)), 0.9) : 0.32
        super.init()
    }

    /// Whether the keys are open.
    var isOpen: Bool { !(dock?.isCollapsed ?? true) }

    // MARK: Presenting

    func present(dock: MultitaskDockManager) {
        DispatchQueue.main.async { [self] in
            self.dock = dock
            guard !dock.isVisible, !dock.apps.isEmpty, let window = dock.keyWindow else { return }
            dock.isVisible = true
            isPresented = true

            let overlay = makeContainer(in: window, dock: dock)
            window.bringSubviewToFront(overlay)
            installTouchWatcher(in: window)
            observeGuestTouches()

            // Each run starts with the keys closed, as Andarium's do.
            if !dock.isCollapsed {
                dock.isCollapsed = true
                dock.notifyDockCollapseChanged()
            }

            overlay.layer.removeAllAnimations()
            overlay.isHidden = false
            overlay.alpha = 0
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                overlay.alpha = 1
            }
        }
    }

    func dismiss(animated: Bool) {
        guard isPresented, let container else { return }
        isPresented = false
        dock?.isVisible = false
        let finish = { [weak self] in
            guard let self, !self.isPresented else { return }
            container.isHidden = true
        }
        if animated {
            UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                container.alpha = 0
            } completion: { _ in finish() }
        } else {
            container.alpha = 0
            finish()
        }
    }

    private func makeContainer(in window: UIWindow, dock: MultitaskDockManager) -> LCGlassDockContainerView {
        if let container {
            if container.superview !== window {
                container.frame = window.bounds
                window.addSubview(container)
            }
            return container
        }

        let overlay = LCGlassDockContainerView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.backgroundColor = .clear
        overlay.controller = self

        let root = AnyView(LiquidGlassDockView(glass: self).environmentObject(dock))
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        host.view.frame = overlay.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.addSubview(host.view)
        window.addSubview(overlay)

        container = overlay
        hostingController = host
        return overlay
    }

    // MARK: Open and close

    func setOpen(_ open: Bool) {
        guard let dock, isOpen != open else { return }
        withAnimation(Self.motion) { dock.isCollapsed = !open }
        dock.notifyDockCollapseChanged()
    }

    /// The click felt on each key press.
    func keyPressed() {
        feedback.impactOccurred()
    }

    func savePosition() {
        let defaults = LCUtils.appGroupUserDefault
        defaults.set(leading, forKey: LCGlassDockDefaults.leading)
        defaults.set(Double(fraction), forKey: LCGlassDockDefaults.fraction)
    }

    // MARK: Touches beside the keys

    private func installTouchWatcher(in window: UIWindow) {
        if let touchWatcher, touchWatcher.view === window { return }
        touchWatcher?.view?.removeGestureRecognizer(touchWatcher!)
        let watcher = LCGlassDockTouchWatcher(target: nil, action: nil)
        watcher.cancelsTouchesInView = false
        watcher.delaysTouchesBegan = false
        watcher.delaysTouchesEnded = false
        watcher.delegate = self
        watcher.onTouchBegan = { [weak self] touch in self?.touchBegan(touch) }
        window.addGestureRecognizer(watcher)
        touchWatcher = watcher
    }

    /// A touch beside the open keys reaches the app under it and closes the
    /// keys, as a touch on Android's screen closes Andarium's. A touch on a
    /// window's bar or resize handle leaves them open: those are the controls
    /// the open keys show the bars for.
    private func touchBegan(_ touch: UITouch) {
        guard isPresented, isOpen, LCGlassDockDefaults.closesOnTouch, let container else { return }
        if interactiveRect.contains(touch.location(in: container)) { return }
        if Self.isWindowChrome(touch.view) { return }
        setOpen(false)
    }

    /// Posted by the apps in multitask windows when a touch begins in them
    /// (LiveContainer/Tweaks/MultitaskTouchSignal.m). Their touches go
    /// straight to their own process, so the window never sees them.
    static let guestTouchNotification = "com.livecontainer.multitask.guestTouchBegan"
    private var observingGuestTouches = false

    private func observeGuestTouches() {
        guard !observingGuestTouches else { return }
        observingGuestTouches = true
        // The controller is a singleton, so it outlives the observation.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let controller = Unmanaged<LCGlassDockController>.fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { controller.guestTouchBegan() }
            },
            Self.guestTouchNotification as CFString,
            nil,
            .deliverImmediately)
    }

    /// A touch in an app's window closes the open keys, as a touch anywhere
    /// in LiveContainer does. The touch itself reaches the app unchanged.
    private func guestTouchBegan() {
        guard isPresented, isOpen, LCGlassDockDefaults.closesOnTouch else { return }
        setOpen(false)
    }

    private static func isWindowChrome(_ view: UIView?) -> Bool {
        var current = view
        while let view = current {
            if view is UINavigationBar || view is LCGlassDockContainerView
                || NSStringFromClass(type(of: view)) == "ResizeHandleView" {
                return true
            }
            current = view.superview
        }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// The overlay over the whole window that holds the keys. It takes a touch
/// only inside the keys' rect; everything else falls through to the apps.
@available(iOS 16.0, *)
final class LCGlassDockContainerView: UIView {
    weak var controller: LCGlassDockController?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, let controller, controller.isPresented,
              !controller.interactiveRect.isNull,
              controller.interactiveRect.contains(point) else { return nil }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// Sees every touch that begins in the window, never recognizes, and never
/// delays or cancels the touch: it only tells the controller one began.
final class LCGlassDockTouchWatcher: UIGestureRecognizer {
    var onTouchBegan: ((UITouch) -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if let touch = touches.first { onTouchBegan?(touch) }
        state = .failed
    }
}

// MARK: - Metrics

enum GlassDockMetrics {
    static let width: CGFloat = 52
    static let keyHeight: CGFloat = 62
    static let rowGap: CGFloat = 10
    static let columnGap: CGFloat = 8
    static let edgeGap: CGFloat = 8
    /// The margin the open group keeps from the top and bottom.
    static let openMargin: CGFloat = 20
    static let iconSize: CGFloat = 38
    /// The edge column: Close above Minimize All.
    static var controlColumnHeight: CGFloat { keyHeight * 2 + rowGap }
    /// A closed key: as tall as an open key, slim. The closed pair stands
    /// where the edge column stands open, so opening only widens the keys.
    static let closedKeyWidth: CGFloat = 14
    /// The closed keys' touch area and inset from the edge.
    static var closedSize: CGSize { CGSize(width: 36, height: controlColumnHeight) }
    static let closedInset: CGFloat = 18
    /// The least distance from the closed keys' centre to the top or bottom.
    static var closedMargin: CGFloat { controlColumnHeight / 2 + openMargin }

    static func appsHeight(count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * keyHeight + CGFloat(count - 1) * rowGap
    }
}

// MARK: - Keys

@available(iOS 16.0, *)
struct LiquidGlassDockView: View {
    @ObservedObject var glass: LCGlassDockController
    @EnvironmentObject var dock: MultitaskDockManager
    @State private var dragStart: CGPoint?
    @Namespace private var keysSpace

    private var open: Bool { !dock.isCollapsed }

    var body: some View {
        GeometryReader { geo in
            keys(in: geo.size)
        }
        .ignoresSafeArea(.keyboard)
        .onPreferenceChange(GlassDockKeysFrameKey.self) { rect in
            glass.interactiveRect = rect
        }
    }

    @ViewBuilder
    private func keys(in size: CGSize) -> some View {
        let leading = glass.leading
        let edgeX: CGFloat = leading ? 0 : size.width
        let inward: CGFloat = leading ? 1 : -1
        let closedY = min(max(GlassDockMetrics.closedMargin, size.height * glass.fraction),
                          size.height - GlassDockMetrics.closedMargin)

        // The apps' column scrolls when it would be taller than the screen.
        let naturalAppsHeight = GlassDockMetrics.appsHeight(count: dock.apps.count)
        let maxAppsHeight = max(GlassDockMetrics.keyHeight, size.height - GlassDockMetrics.openMargin * 2)
        let appsHeight = min(naturalAppsHeight, maxAppsHeight)
        let groupHeight = max(GlassDockMetrics.controlColumnHeight, appsHeight)
        // The edge column opens where the closed keys are: the group's top is
        // the column's top (the columns are top-aligned), kept on screen.
        let half = groupHeight / 2 + GlassDockMetrics.openMargin
        let alignedY = closedY - GlassDockMetrics.controlColumnHeight / 2 + groupHeight / 2
        let openY = min(max(half, alignedY), max(half, size.height - half))
        let hasApps = !dock.apps.isEmpty
        let groupWidth: CGFloat = hasApps
            ? GlassDockMetrics.width * 2 + GlassDockMetrics.columnGap
            : GlassDockMetrics.width

        ZStack {
            if open {
                // A soft shade behind the group keeps it legible over any app.
                // It takes no touch: one beside the group reaches the app,
                // which closes the keys.
                RadialGradient(
                    colors: [.black.opacity(0.5), .black.opacity(0.16), .black.opacity(0)],
                    center: UnitPoint(x: edgeX / max(size.width, 1), y: openY / max(size.height, 1)),
                    startRadius: 20, endRadius: 300
                )
                .allowsHitTesting(false)
                .transition(.opacity)

                LCDockGlassGroup(spacing: 4) {
                    HStack(alignment: .top, spacing: GlassDockMetrics.columnGap) {
                        if leading {
                            controlColumn(leading: leading)
                            if hasApps { appsColumn(height: appsHeight, natural: naturalAppsHeight, leading: leading) }
                        } else {
                            if hasApps { appsColumn(height: appsHeight, natural: naturalAppsHeight, leading: leading) }
                            controlColumn(leading: leading)
                        }
                    }
                }
                .background(GlassDockFrameReporter())
                .accessibilityAction(.escape) { glass.setOpen(false) }
                .position(x: edgeX + inward * (GlassDockMetrics.edgeGap + groupWidth / 2), y: openY)
            } else {
                ClosedGlassDockKeys(space: keysSpace, leading: leading)
                    .background(GlassDockFrameReporter())
                    .accessibilityAction { glass.setOpen(true) }
                    .accessibilityActions { closedKeysActions }
                    .position(x: edgeX + inward * GlassDockMetrics.closedInset, y: closedY)
                    .gesture(dragKeys(size: size))
                    .onTapGesture { glass.setOpen(true) }
            }
        }
    }

    /// What VoiceOver can do with the closed keys besides opening them: move
    /// them as a drag would.
    @ViewBuilder
    private var closedKeysActions: some View {
        Button(glass.leading
               ? glassDockLoc("lc.glassDock.moveRight", "Move to the right edge")
               : glassDockLoc("lc.glassDock.moveLeft", "Move to the left edge")) {
            withAnimation(LCGlassDockController.snappy) { glass.leading.toggle() }
            glass.savePosition()
        }
        if glass.fraction > 0.15 {
            Button(glassDockLoc("lc.glassDock.moveUp", "Move up")) {
                withAnimation(LCGlassDockController.snappy) { glass.fraction = max(0.1, glass.fraction - 0.15) }
                glass.savePosition()
            }
        }
        if glass.fraction < 0.85 {
            Button(glassDockLoc("lc.glassDock.moveDown", "Move down")) {
                withAnimation(LCGlassDockController.snappy) { glass.fraction = min(0.9, glass.fraction + 0.15) }
                glass.savePosition()
            }
        }
    }

    /// On the edge, where Andarium has Power above the volume rocker: Close
    /// (back to the slim keys, which also hides maximized windows' bars) above
    /// Minimize All.
    private func controlColumn(leading: Bool) -> some View {
        VStack(spacing: GlassDockMetrics.rowGap) {
            GlassDockKey(
                symbol: leading ? "chevron.left" : "chevron.right",
                label: glassDockLoc("lc.glassDock.close", "Close"),
                hint: glassDockLoc("lc.glassDock.closeHint", "Hides the keys and the bars of maximized windows")
            ) {
                glass.keyPressed()
                glass.setOpen(false)
            }
            .matchedGeometryEffect(id: "power", in: keysSpace)

            GlassDockKey(
                symbol: "rectangle.stack.badge.minus",
                label: glassDockLoc("lc.glassDock.minimizeAll", "Minimize All")
            ) {
                glass.keyPressed()
                dock.minimizeAllWindows()
            }
            .matchedGeometryEffect(id: "rocker", in: keysSpace)
        }
        .foregroundStyle(.primary)
    }

    /// Beside the edge column, where Andarium has Settings, Back and Home: one
    /// glass key per running app. A tap brings its window to the front.
    @ViewBuilder
    private func appsColumn(height: CGFloat, natural: CGFloat, leading: Bool) -> some View {
        let column = VStack(spacing: GlassDockMetrics.rowGap) {
            ForEach(dock.apps) { app in
                GlassDockAppKey(app: app) { location in
                    glass.keyPressed()
                    _ = dock.bringMultitaskViewToFront(uuid: app.appUUID, from: location)
                }
            }
        }

        Group {
            if natural > height {
                ScrollView(.vertical, showsIndicators: false) { column }
                    .frame(height: height)
            } else {
                column
            }
        }
        .transition(
            .asymmetric(
                insertion: .scale(scale: 0.6, anchor: leading ? .leading : .trailing)
                    .combined(with: .opacity)
                    .animation(.spring(response: 0.34, dampingFraction: 0.75).delay(0.04)),
                removal: .opacity.animation(.easeOut(duration: 0.12))
            )
        )
    }

    private func dragKeys(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = CGPoint(x: glass.leading ? 0 : size.width, y: size.height * glass.fraction)
                }
                guard let start = dragStart, size.height > 0 else { return }
                let y = start.y + value.translation.height
                glass.fraction = min(max(0.1, y / size.height), 0.9)
            }
            .onEnded { value in
                // Dragged across the middle: the keys move to the other edge.
                let x = value.location.x
                if glass.leading && x > size.width * 0.6 {
                    withAnimation(LCGlassDockController.snappy) { glass.leading = false }
                } else if !glass.leading && x < size.width * 0.4 {
                    withAnimation(LCGlassDockController.snappy) { glass.leading = true }
                }
                dragStart = nil
                glass.savePosition()
            }
    }
}

/// Reports the keys' frame, so the overlay takes touches there and nowhere else.
@available(iOS 16.0, *)
private struct GlassDockFrameReporter: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(key: GlassDockKeysFrameKey.self, value: proxy.frame(in: .global))
        }
    }
}

private struct GlassDockKeysFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = value.union(nextValue())
    }
}

/// The closed keys: two slim Liquid Glass keys on the screen edge, each as
/// tall as the open key it widens into (Close above Minimize All).
@available(iOS 16.0, *)
struct ClosedGlassDockKeys: View {
    let space: Namespace.ID
    let leading: Bool

    var body: some View {
        LCDockGlassGroup(spacing: 4) {
            VStack(spacing: GlassDockMetrics.rowGap) {
                key
                    .matchedGeometryEffect(id: "power", in: space)
                key
                    .matchedGeometryEffect(id: "rocker", in: space)
            }
        }
        // As far from the edge as the open keys: opening only widens them inward.
        .padding(leading ? .leading : .trailing, GlassDockMetrics.edgeGap)
        .frame(width: GlassDockMetrics.closedSize.width, height: GlassDockMetrics.closedSize.height,
               alignment: leading ? .leading : .trailing)
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel(glassDockLoc("lc.glassDock.label", "Multitask keys"))
        .accessibilityHint(glassDockLoc("lc.glassDock.hint", "Opens the running apps and Minimize All"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("glass-dock-keys")
    }

    /// The same glass as the open keys, with nothing on it.
    private var key: some View {
        Color.clear
            .frame(width: GlassDockMetrics.closedKeyWidth, height: GlassDockMetrics.keyHeight)
            .lcDockGlass(Capsule())
    }
}

/// A key of the open group: a symbol in a glass capsule.
@available(iOS 16.0, *)
struct GlassDockKey: View {
    let symbol: String
    let label: String
    var hint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: GlassDockMetrics.width, height: GlassDockMetrics.keyHeight)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .lcDockGlass(Capsule())
        .accessibilityLabel(label)
        .accessibilityHint(hint ?? "")
    }
}

/// A running app's key: its icon in a glass capsule.
@available(iOS 16.0, *)
struct GlassDockAppKey: View {
    let app: DockAppModel
    /// Gets where the key was tapped, in window coordinates, for the window to
    /// grow from there; nil from VoiceOver.
    let action: (CGPoint?) -> Void
    @State private var icon: UIImage?
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false

    var body: some View {
        ZStack {
            if let icon {
                IconImageView(icon: icon)
                    .frame(width: GlassDockMetrics.iconSize, height: GlassDockMetrics.iconSize)
            } else {
                RoundedRectangle(cornerRadius: GlassDockMetrics.iconSize * 0.2667)
                    .fill(Color.primary.opacity(0.15))
                    .frame(width: GlassDockMetrics.iconSize, height: GlassDockMetrics.iconSize)
            }
        }
        .frame(width: GlassDockMetrics.width, height: GlassDockMetrics.keyHeight)
        .contentShape(Capsule())
        .lcDockGlass(Capsule())
        .gesture(SpatialTapGesture(coordinateSpace: .global).onEnded { value in action(value.location) })
        .accessibilityElement()
        .accessibilityLabel(app.appName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action(nil) }
        .onAppear { loadIcon(useCache: true) }
        .onChange(of: darkModeIcon) { _ in loadIcon(useCache: false) }
    }

    /// Loads the icon as the classic dock does, sharing its cache.
    private func loadIcon(useCache: Bool) {
        let cacheKey = "\(app.appName)_\(app.appUUID)"
        if useCache, let cached = IconCacheManager.shared.getIcon(for: cacheKey) {
            icon = cached
            return
        }
        let app = self.app
        let dark = darkModeIcon
        DispatchQueue.global(qos: .userInitiated).async {
            let info = app.appInfo ?? AppInfoProvider.shared.findAppInfo(appName: app.appName, dataUUID: app.appUUID)
            let loaded = info?.iconIsDarkIcon(dark)
            DispatchQueue.main.async {
                guard let loaded else { return }
                icon = loaded
                IconCacheManager.shared.setIcon(loaded, for: cacheKey)
            }
        }
    }
}

// MARK: - Glass

@available(iOS 16.0, *)
extension View {
    /// Liquid Glass where the system has it; otherwise a thin material with
    /// a hairline, so the keys look alike on older systems.
    @ViewBuilder
    func lcDockGlass<S: Shape>(_ shape: S, interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            if interactive {
                glassEffect(.regular.interactive(), in: shape)
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.22), lineWidth: 0.6))
                .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 2)
        }
    }
}

/// `GlassEffectContainer` where the system has Liquid Glass, so the keys
/// blend into each other as they swell; the bare content elsewhere.
@available(iOS 16.0, *)
struct LCDockGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

// MARK: - Settings

/// The glass dock's rows in Multitasking settings.
struct LCGlassDockSettingsSection: View {
    @AppStorage(LCGlassDockDefaults.enabled, store: LCUtils.appGroupUserDefault) var glassDock = true
    @AppStorage(LCGlassDockDefaults.closeOnTouch, store: LCUtils.appGroupUserDefault) var closeOnTouch = true

    var body: some View {
        Section {
            Toggle(isOn: $glassDock) {
                Text(glassDockLoc("lc.settings.glassDock", "Liquid Glass Side Keys"))
            }
            if glassDock {
                Toggle(isOn: $closeOnTouch) {
                    Text(glassDockLoc("lc.settings.glassDockCloseOnTouch", "Close Keys When Touching an App"))
                }
            }
        } footer: {
            Text(glassDockLoc(
                "lc.settings.glassDockFooter",
                "Shows the dock as slim glass keys on the screen edge. Tap them for the running apps and Minimize All; drag them along the edge or across to the other side. While they are closed, maximized windows hide their bar."))
        }
    }
}

/// Shows a classic-dock settings row only while the classic dock is chosen.
struct LCClassicDockOnly: ViewModifier {
    @AppStorage(LCGlassDockDefaults.enabled, store: LCUtils.appGroupUserDefault) var glassDock = true

    func body(content: Content) -> some View {
        if !glassDock {
            content
        }
    }
}
