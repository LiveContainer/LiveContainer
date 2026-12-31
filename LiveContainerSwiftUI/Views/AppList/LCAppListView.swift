import SwiftUI
import UIKit

enum LCAppListLayout: String, CaseIterable {
    case grid
    case list

    var title: String { "lc.appList.layout.\(rawValue)".loc }
    var image: UIImage? { UIImage(systemName: self == .grid ? "square.grid.2x2" : "list.bullet") }
}

// The tab bar and the optional Apps sheet both host the same UIKit navigation stack.
struct LCAppListView: UIViewControllerRepresentable {
    @EnvironmentObject private var sharedModel: SharedModel
    @EnvironmentObject private var sceneDelegate: SceneDelegate
    @EnvironmentObject private var downloadHelper: DownloadHelper
    @AppStorage("LCIconColumns", store: LCUtils.appGroupUserDefault) private var columns = LCAppGridLayout.defaultColumns
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkIcon = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) private var strictHiding = false
    @AppStorage("LCAppListLayout", store: LCUtils.appGroupUserDefault) private var layout = LCAppListLayout.grid
    @AppStorage("LCAppListSortOrder", store: LCUtils.appGroupUserDefault) private var listSort: LCAppSortOrder?

    func makeUIViewController(context: Context) -> UINavigationController {
        let home = LCAppListViewController(sharedModel: sharedModel, sceneDelegate: sceneDelegate, downloadHelper: downloadHelper)
        home.selectLayout = { layout = $0 }
        home.selectListSort = { listSort = $0 }
        return UINavigationController(rootViewController: home)
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        guard let home = navigation.viewControllers.first as? LCAppListViewController else { return }
        home.update(columns: columns, darkIcon: darkIcon, strictHiding: strictHiding, layout: layout, listSort: listSort)
    }
}

extension LCAppGridLayout {
    static let defaultColumns = SharedModel.isPhone ? 4 : 6
}

final class LCAppListViewController: UIViewController, LCAppModelDelegate, UISearchResultsUpdating {
    let sharedModel: SharedModel
    let sceneDelegate: SceneDelegate
    let downloadHelper: DownloadHelper
    private let grid = LCAppGrid()
    private let search = UISearchController(searchResultsController: nil)
    private let sortButton = UIButton(type: .system)
    let installProgress = UIProgressView(progressViewStyle: .bar)
    var installObserver: NSKeyValueObservation?
    var installing = false {
        didSet {
            installProgress.isHidden = !installing
            if !installing {
                installObserver = nil
                installProgress.progress = 0
            }
            updateToolbar()
        }
    }
    var exportTemporaryDirectory: URL?
    weak var webController: UIViewController?

    var selectLayout: ((LCAppListLayout) -> Void)?
    var selectListSort: ((LCAppSortOrder?) -> Void)?
    private var layout = LCAppListLayout.grid
    private var listSort: LCAppSortOrder?
    // Both the grid and an unsorted list use the saved per-section order.
    private var activeSort: LCAppSortOrder? { layout == .list ? listSort : nil }
    private var columns = LCAppGridLayout.defaultColumns
    private var darkIcon = false
    private var strictHiding = false
    private var lastApps: [LCAppModel] = []
    private var lastHiddenApps: [LCAppModel] = []
    private var unlocked = false
    private var query = ""
    var canEditLayout: Bool { sharedModel.canEditAppGrid && query.isEmpty && activeSort == nil }

    init(sharedModel: SharedModel, sceneDelegate: SceneDelegate, downloadHelper: DownloadHelper) {
        self.sharedModel = sharedModel
        self.sceneDelegate = sceneDelegate
        self.downloadHelper = downloadHelper
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let exportTemporaryDirectory {
            try? FileManager.default.removeItem(at: exportTemporaryDirectory)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "lc.appList.myApps".loc
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .always
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        definesPresentationContext = true
        if #available(iOS 16.0, *) {
            navigationItem.preferredSearchBarPlacement = .stacked
        }
        navigationItem.hidesSearchBarWhenScrolling = true

        var sortStyle = UIButton.Configuration.plain()
        sortStyle.contentInsets = .zero
        sortStyle.imagePlacement = .trailing
        sortStyle.imagePadding = 4
        sortStyle.titleLineBreakMode = .byTruncatingTail
        sortStyle.image = UIImage(systemName: "chevron.up.chevron.down",
                                  withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
        sortButton.configuration = sortStyle
        sortButton.showsMenuAsPrimaryAction = true
        sortButton.accessibilityLabel = "lc.storage.sortBy".loc
        sortButton.translatesAutoresizingMaskIntoConstraints = false

        if !sharedModel.canEditAppGrid {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshSharedLayout),
                                                   name: UIScene.didActivateNotification, object: nil)
        }
        grid.controller = self
        let collection = grid.collection
        // Search animates the top inset while the keyboard resizes the host.
        // Keep the grid's top edge fixed even if its height and position animate out of sync.
        collection.layer.anchorPoint = CGPoint(x: 0.5, y: 0)
        collection.frame = view.bounds
        collection.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collection)
        setContentScrollView(collection, for: .top)
        installProgress.isHidden = !installing
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Settings may have changed an icon, lock state or the selected container.
        refresh()
    }

    @objc private func refreshSharedLayout(_ notification: Notification) {
        guard let scene = view.window?.windowScene, notification.object as? UIScene === scene else { return }
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Attach after the initial scroll position is set so search starts collapsed.
        if navigationItem.searchController == nil {
            navigationItem.searchController = search
        }
        navigationController?.navigationBar.attachProgressView(installProgress)
        attachSortButton()
        handleAppRequest()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        attachSortButton()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sortButton.removeFromSuperview()
        installProgress.removeFromSuperview()
        if isEditing { setEditing(false, animated: false) }
    }

    func update(columns: Int, darkIcon: Bool, strictHiding: Bool, layout: LCAppListLayout, listSort: LCAppSortOrder?) {
        let layoutChanged = self.layout != layout || self.listSort != listSort
        let changed = layoutChanged || self.columns != columns || self.darkIcon != darkIcon
            || self.strictHiding != strictHiding || sharedModel.apps != lastApps
            || sharedModel.hiddenApps != lastHiddenApps || sharedModel.isHiddenAppUnlocked != unlocked
        self.layout = layout
        self.listSort = listSort
        self.columns = columns
        self.darkIcon = darkIcon
        self.strictHiding = strictHiding
        guard isViewLoaded else { return }
        if changed {
            if isEditing && (layoutChanged || !canEditLayout) { setEditing(false, animated: false) }
            let countChanged = sharedModel.apps.count != lastApps.count || sharedModel.hiddenApps.count != lastHiddenApps.count
            refresh(animateChanges: !layoutChanged && countChanged && unlocked == sharedModel.isHiddenAppUnlocked)
        }
        if sharedModel.appRequest != nil {
            DispatchQueue.main.async { [weak self] in self?.handleAppRequest() }
        }
    }

    func appDidLaunch() {
        if activeSort == .lastLaunched { refresh(animateChanges: true) }
    }

    private func refresh(animateChanges: Bool = false) {
        lastApps = sharedModel.apps
        lastHiddenApps = sharedModel.hiddenApps
        unlocked = sharedModel.isHiddenAppUnlocked
        for model in lastApps + lastHiddenApps {
            model.delegate = self
        }

        func results(_ apps: [LCAppModel], hidden: Bool) -> [LCAppModel] {
            let custom = sharedModel.gridOrder(hidden: hidden).restore(apps, id: \.gridIdentifier)
            let ordered = activeSort.map { custom.sorted(by: $0.precedes) } ?? custom
            guard !query.isEmpty else { return ordered }
            return ordered.filter {
                $0.displayName.localizedCaseInsensitiveContains(query) || $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
            }
        }

        let visible = results(lastApps, hidden: false)
        // Never let a search or the total count reveal a locked app.
        let showHidden = strictHiding ? unlocked : !lastHiddenApps.isEmpty
        let hidden = unlocked ? results(lastHiddenApps, hidden: true) : []
        let count = visible.count + hidden.count
        var footer: [String] = []
        if showHidden && lastHiddenApps.isEmpty {
            footer.append("lc.appList.hideAppTip".loc)
        }
        if count > 0 || !query.isEmpty {
            footer.append("lc.appList.appCounter %lld".localizeWithFormat(count))
        } else {
            footer.append((sharedModel.multiLCStatus == 2 ? "lc.appList.convertToSharedToShowInLC2" : "lc.appList.installTip").loc)
        }
        if sharedModel.multiLCStatus == 2 {
            footer.append("lc.appList.manageInPrimaryTip".loc)
        }
        grid.display(visible, hidden: showHidden ? hidden : nil,
                     skeletonCount: showHidden && !unlocked ? lastHiddenApps.count : 0,
                     footer: footer.joined(separator: "\n\n"),
                     darkIcon: darkIcon, columns: columns, layout: layout, animateChanges: animateChanges)
        updateToolbar()
    }

    private func updateToolbar() {
        sortButton.isHidden = layout != .list || isEditing
        if !sortButton.isHidden {
            let title = listSort?.title ?? "lc.appList.sort.custom".loc
            sortButton.configuration?.title = title
            sortButton.accessibilityValue = title
            sortButton.menu = makeSortMenu()
        }
        if isEditing {
            navigationItem.leftBarButtonItems = nil
            navigationItem.rightBarButtonItems = [UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
                self?.setEditing(false, animated: true)
            })]
            return
        }
        var left = [UIBarButtonItem]()
        if sharedModel.multiLCStatus != 2 {
            if installing {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                left.append(UIBarButtonItem(customView: spinner))
            } else {
                let menu = UIMenu(children: [
                    UIAction(title: "lc.appList.installFromIpa".loc, image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                        self?.chooseIPA()
                    },
                    UIAction(title: "lc.appList.installFromUrl".loc, image: UIImage(systemName: "link.badge.plus")) { [weak self] _ in
                        Task { await self?.startInstallFromUrl() }
                    }
                ])
                left.append(UIBarButtonItem(systemItem: .add, menu: menu))
            }
        }
        if UserDefaults.sideStoreExist() {
            left.append(makeSideStoreItem())
        } else {
            left.append(UIBarButtonItem(image: UIImage(systemName: "questionmark"), primaryAction: UIAction(title: "lc.helpView.title".loc) { [weak self] _ in
                self?.showHelp()
            }))
        }
        navigationItem.leftBarButtonItems = left
        let link = UIBarButtonItem(image: UIImage(systemName: "link"), primaryAction: UIAction(title: "lc.appList.openLink".loc) { [weak self] _ in
            Task { await self?.promptForLink() }
        })
        link.accessibilityLabel = "lc.appList.openLink".loc
        navigationItem.rightBarButtonItems = [makeLayoutItem(), link]
    }

    private func makeLayoutItem() -> UIBarButtonItem {
        let choices = LCAppListLayout.allCases.map { mode in
            UIAction(title: mode.title, image: mode.image, state: layout == mode ? .on : .off) { [weak self] _ in
                self?.selectLayout?(mode)
            }
        }
        var sections = [UIMenu(options: [.displayInline, .singleSelection], children: choices)]
        if sharedModel.canEditAppGrid {
            let enabled = canEditLayout && (!lastApps.isEmpty || (unlocked && !lastHiddenApps.isEmpty))
            let edit = UIAction(title: "lc.appList.editLayout".loc, image: UIImage(systemName: "pencil"),
                                attributes: enabled ? [] : .disabled) { [weak self] _ in
                self?.setEditing(true, animated: true)
            }
            sections.append(UIMenu(options: .displayInline, children: [edit]))
        }
        let item = UIBarButtonItem(image: layout.image, menu: UIMenu(children: sections))
        item.accessibilityLabel = "lc.appList.layout".loc
        item.accessibilityValue = layout.title
        return item
    }

    private func attachSortButton() {
        // Search temporarily detaches the large title row. Keep all constraints inside it.
        guard let bar = navigationController?.navigationBar, bar.topItem === navigationItem,
              let row = bar.subviews.first(where: {
                  String(describing: type(of: $0)).hasSuffix("NavigationBarLargeTitleView")
              }),
              sortButton.superview !== row else { return }
        let inset = LCAppGridLayout.horizontalInset
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .largeTitle).pointSize, weight: .bold)
        let titleWidth = (title ?? "").size(withAttributes: [.font: font]).width
        row.addSubview(sortButton)
        let availableWidth = sortButton.widthAnchor.constraint(lessThanOrEqualTo: row.safeAreaLayoutGuide.widthAnchor,
                                                               constant: -(titleWidth + 2 * inset + 12))
        availableWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            sortButton.trailingAnchor.constraint(equalTo: row.safeAreaLayoutGuide.trailingAnchor, constant: -inset),
            sortButton.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -5),
            sortButton.heightAnchor.constraint(equalToConstant: 44),
            sortButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            availableWidth
        ])
    }

    private func makeSortMenu() -> UIMenu {
        let orders: [LCAppSortOrder?] = [nil] + LCAppSortOrder.allCases
        let choices = orders.map { order in
            UIAction(title: order?.title ?? "lc.appList.sort.custom".loc, state: listSort == order ? .on : .off) { [weak self] _ in
                self?.selectListSort?(order)
            }
        }
        return UIMenu(options: .singleSelection, children: choices)
    }

    private func makeSideStoreItem() -> UIBarButtonItem {
        let button = UIButton(type: .custom)
        button.accessibilityLabel = "SideStore"
        button.addAction(UIAction { [weak self] _ in
            LCUtils.openSideStore(delegate: self)
        }, for: .primaryActionTriggered)

        let icon = BuiltInSideStoreAppInfo.shared.iconIsDarkIcon(darkIcon)
        let imageView = UIImageView(image: icon?.withRenderingMode(.alwaysOriginal) ?? UIImage(systemName: "app"))
        let side = min(32, UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight.rounded())
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        imageView.layer.cornerRadius = side * 16 / 60
        imageView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(imageView)
        let height = button.heightAnchor.constraint(equalToConstant: 44)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            height,
            imageView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: side),
            imageView.heightAnchor.constraint(equalToConstant: side)
        ])
        return UIBarButtonItem(customView: button)
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        guard editing != isEditing, !editing || canEditLayout else { return }
        super.setEditing(editing, animated: animated)
        if editing {
            view.endEditing(true)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        search.searchBar.isUserInteractionEnabled = !editing
        grid.setEditingLayout(editing)
        updateToolbar()
    }

    func unlockHiddenApps() {
        guard !isEditing, !sharedModel.isHiddenAppUnlocked else { return }
        Task {
            do {
                // The shared model publishes a successful unlock to the grid.
                _ = try await LCUtils.authenticateUser()
            } catch {
                showError(error.localizedDescription)
            }
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != text else { return }
        query = text
        refresh()
    }

    func closeNavigationView() {
        navigationController?.popToRootViewController(animated: true)
    }
}
