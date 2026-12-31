import UIKit

@MainActor
final class LCAppGrid: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                       UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    weak var controller: LCAppListViewController?
    // A locked icon occupies a slot without exposing its model.
    private var groups: [[LCAppModel?]] = [[]]
    private var footer = ""
    private var layout = LCAppListLayout.grid
    private var columns = LCAppGridLayout.defaultColumns
    private var darkIcon = false
    private var canEditLayout: Bool { controller?.canEditLayout == true }
    private var editingLayout = false
    let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())

    override init() {
        super.init()
        // Keep the counter independent of the optional hidden section so it moves with the grid.
        let counter = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(56)),
            elementKind: UICollectionView.elementKindSectionFooter, alignment: .bottom)
        let inset = LCAppGridLayout.horizontalInset
        counter.contentInsets = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.boundarySupplementaryItems = [counter]
        collection.collectionViewLayout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            self?.section(index, environment: environment)
        }, configuration: configuration)
        collection.register(LCAppIconCell.self, forCellWithReuseIdentifier: "icon")
        collection.register(LCAppListCell.self, forCellWithReuseIdentifier: "row")
        collection.register(LCAppSkeletonCell.self, forCellWithReuseIdentifier: "skeleton")
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            collection.register(LCAppGridLabel.self, forSupplementaryViewOfKind: kind, withReuseIdentifier: kind)
        }
        collection.dataSource = self
        collection.delegate = self
        collection.dragDelegate = self
        collection.dropDelegate = self
        collection.alwaysBounceVertical = true
        collection.keyboardDismissMode = .onDrag
        collection.backgroundColor = .systemBackground

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdBackground))
        hold.delegate = self
        collection.addGestureRecognizer(hold)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapBackground))
        tap.delegate = self
        collection.addGestureRecognizer(tap)
    }

    func display(_ apps: [LCAppModel], hidden: [LCAppModel]?, skeletonCount: Int, footer: String,
                 darkIcon: Bool, columns: Int, layout: LCAppListLayout, animateChanges: Bool) {
        var next: [[LCAppModel?]] = [apps]
        if let hidden {
            next.append(skeletonCount > 0 ? Array(repeating: nil, count: skeletonCount) : hidden)
        }
        let animate = animateChanges && collection.window != nil && !UIAccessibility.isReduceMotionEnabled
            && self.layout == layout && self.columns == columns && self.darkIcon == darkIcon && groups != next
        self.layout = layout
        self.columns = columns
        self.darkIcon = darkIcon
        self.footer = footer
        collection.dragInteractionEnabled = canReorder
        guard animate else {
            groups = next
            collection.collectionViewLayout.invalidateLayout()
            collection.reloadData()
            return
        }

        collection.layoutIfNeeded()
        let previous = groups
        collection.performBatchUpdates {
            groups = next
            if next.count > previous.count {
                collection.insertSections(IndexSet(integer: 1))
            } else if next.count < previous.count {
                collection.deleteSections(IndexSet(integer: 1))
            }
            for section in 0..<min(previous.count, next.count) {
                for change in next[section].difference(from: previous[section]) {
                    switch change {
                    case .remove(let index, _, _):
                        collection.deleteItems(at: [IndexPath(item: index, section: section)])
                    case .insert(let index, _, _):
                        collection.insertItems(at: [IndexPath(item: index, section: section)])
                    }
                }
            }
            for case let label as LCAppGridLabel in collection.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
                label.configure(footer, header: false)
            }
        }
    }

    private func section(_ index: Int, environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let traits = environment.traitCollection
        let grid = LCAppGridLayout(columns: columns, width: environment.container.effectiveContentSize.width,
                                   isPad: traits.userInterfaceIdiom == .pad)
        let height = layout == .list ? LCAppListCell.rowHeight(for: traits) : grid.rowHeight
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let row = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitem: item, count: layout == .list ? 1 : grid.columns)
        let section = NSCollectionLayoutSection(group: row)
        let inset = LCAppGridLayout.horizontalInset
        section.contentInsets = .init(top: 4, leading: inset, bottom: 0, trailing: inset)
        if index == 1 {
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(48)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)]
        }
        return section
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        groups.count
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        groups[section].count
    }

    private func model(at indexPath: IndexPath) -> LCAppModel? {
        guard groups.indices.contains(indexPath.section),
              groups[indexPath.section].indices.contains(indexPath.item) else { return nil }
        return groups[indexPath.section][indexPath.item]
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath) as! LCAppGridLabel
        if kind == UICollectionView.elementKindSectionHeader {
            view.configure("lc.appList.hiddenApps".loc, header: true)
        } else {
            view.configure(footer, header: false)
            view.onTripleTap = { [weak self] in self?.controller?.unlockHiddenApps() }
        }
        return view
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let model = model(at: indexPath) else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "skeleton", for: indexPath) as! LCAppSkeletonCell
            cell.layout = layout
            return cell
        }
        if layout == .list {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "row", for: indexPath) as! LCAppListCell
            cell.configure(model, darkIcon: darkIcon)
            cell.setEditingLayout(editingLayout)
            cell.onLaunch = { [weak self, weak model] in
                guard let self, let model, !self.editingLayout else { return }
                self.controller?.launch(model)
            }
            cell.onOpenSettings = { [weak self, weak model] in
                guard let model else { return }
                self?.controller?.openSettings(model)
            }
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "icon", for: indexPath) as! LCAppIconCell
        cell.configure(model, darkIcon: darkIcon)
        cell.setEditingLayout(editingLayout)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard !editingLayout else { return }
        guard let model = model(at: indexPath) else {
            controller?.unlockHiddenApps()
            return
        }
        if layout == .grid { controller?.launch(model) }
    }

    func collectionView(_ collectionView: UICollectionView,
                        contextMenuConfigurationForItemAt indexPath: IndexPath,
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let model = model(at: indexPath), !editingLayout, !model.isAppRunning, !model.isSigningInProgress else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            self?.controller?.menu(for: model)
        }
    }

    func collectionView(_ collectionView: UICollectionView,
                        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath,
              let cell = collectionView.cellForItem(at: indexPath) as? LCAppIconCell else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = cell.previewPath
        return UITargetedPreview(view: cell, parameters: parameters)
    }

    func setEditingLayout(_ value: Bool) {
        editingLayout = value
        if layout == .list {
            collection.isEditing = value
            collection.dragInteractionEnabled = canReorder
        }
        for cell in collection.visibleCells {
            (cell as? LCAppIconCell)?.setEditingLayout(value)
            (cell as? LCAppListCell)?.setEditingLayout(value)
        }
    }

    @objc private func holdBackground(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began, canEditLayout, groups.joined().contains(where: { $0 != nil }) {
            controller?.setEditing(true, animated: true)
        }
    }

    @objc private func tapBackground() {
        collection.window?.endEditing(true)
        if editingLayout { controller?.setEditing(false, animated: true) }
    }

    private var canReorder: Bool {
        canEditLayout && (layout == .grid || editingLayout)
    }

    func collectionView(_ collectionView: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool {
        guard canReorder, let app = model(at: indexPath) else { return false }
        return !app.isAppRunning && !app.isSigningInProgress
    }

    func collectionView(_ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath original: IndexPath,
                        atCurrentIndexPath current: IndexPath, toProposedIndexPath proposed: IndexPath) -> IndexPath {
        proposed.section == original.section ? proposed : current
    }

    func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
        guard canReorder, source.section == destination.section, source != destination,
              let app = model(at: source) else { return }
        let section = source.section
        groups[section].remove(at: source.item)
        groups[section].insert(app, at: destination.item)
        controller?.sharedModel.gridOrder(hidden: section == 1).save(groups[section].compactMap { $0?.gridIdentifier })
    }

    // Keep the drag local. Neither hidden app metadata nor a launch URL goes on the pasteboard.
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard self.collectionView(collectionView, canMoveItemAt: indexPath),
              let model = model(at: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = model
        session.localContext = self
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool {
        true
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = (collectionView.cellForItem(at: indexPath) as? LCAppIconCell)?.previewPath
        return parameters
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: UIDragSession) {
        controller?.setEditing(true, animated: true)
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession?.localContext as? LCAppGrid === self || session.canLoadObjects(ofClass: NSURL.self)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        if session.localDragSession?.localContext as? LCAppGrid === self {
            guard canEditLayout, let app = session.items.first?.localObject as? LCAppModel,
                  let destinationIndexPath, groups.indices.contains(destinationIndexPath.section),
                  groups[destinationIndexPath.section].contains(app) else {
                return UICollectionViewDropProposal(operation: .forbidden)
            }
            return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
        }
        return UICollectionViewDropProposal(operation: .copy, intent: .unspecified)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard let item = coordinator.items.first else { return }
        guard coordinator.session.localDragSession?.localContext as? LCAppGrid === self else {
            _ = item.dragItem.itemProvider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url else { return }
                Task { @MainActor in await self?.controller?.promptForLink(url.absoluteString) }
            }
            return
        }
        guard canEditLayout, let source = item.sourceIndexPath,
              let app = item.dragItem.localObject as? LCAppModel, model(at: source) === app,
              let proposed = coordinator.destinationIndexPath, proposed.section == source.section else { return }
        let section = source.section
        let target = min(proposed.item, groups[section].count - 1)
        let destination = IndexPath(item: target, section: section)
        if target != source.item {
            collectionView.performBatchUpdates {
                self.collectionView(collectionView, moveItemAt: source, to: destination)
                collectionView.moveItem(at: source, to: destination)
            }
        }
        coordinator.drop(item.dragItem, toItemAt: destination)
    }
}

extension LCAppGrid: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is LCAppGridLabel) && collection.indexPathForItem(at: touch.location(in: collection)) == nil
    }
}

extension LCAppModel {
    var gridIdentifier: String {
        LCAppGridOrder.identifier(bundleID: bundleIdentifier, relativePath: appInfo.relativeBundlePath ?? "")
    }
}

private final class LCAppGridLabel: UICollectionReusableView {
    private let label = UILabel()
    var onTripleTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tripleTap))
        tap.numberOfTapsRequired = 3
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, header: Bool) {
        label.text = text
        label.font = header ? UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 22))
                            : .preferredFont(forTextStyle: .body)
        label.textAlignment = header ? .natural : .center
        label.textColor = header ? .label : .secondaryLabel
        label.accessibilityTraits = header ? .header : .staticText
        isUserInteractionEnabled = !header
    }

    @objc private func tripleTap() {
        onTripleTap?()
    }
}
