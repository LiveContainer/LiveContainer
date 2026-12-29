import UIKit

@MainActor
final class LCAppGrid: NSObject, UICollectionViewDataSource, UICollectionViewDelegate,
                       UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    weak var controller: LCAppListViewController?
    // A locked icon occupies a slot without exposing its model.
    private var groups: [[LCAppModel?]] = [[]]
    private var footer = ""
    private var headingCount = ""
    private var columns = LCAppGridLayout.defaultColumns
    private var darkIcon = false
    private var canEditLayout: Bool { controller?.canEditLayout == true }
    private var editingLayout = false
    let collection = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())

    override init() {
        super.init()
        // Keep helper text independent of the optional hidden section so it stays below the grid.
        let gridFooter = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(56)),
            elementKind: UICollectionView.elementKindSectionFooter, alignment: .bottom)
        let inset = LCAppGridLayout.horizontalInset
        gridFooter.contentInsets = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        configuration.boundarySupplementaryItems = [gridFooter]
        collection.collectionViewLayout = UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            self?.section(index, width: environment.container.effectiveContentSize.width)
        }, configuration: configuration)
        collection.register(LCAppIconCell.self, forCellWithReuseIdentifier: "icon")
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
        collection.backgroundColor = .clear

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holdBackground))
        hold.delegate = self
        collection.addGestureRecognizer(hold)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapBackground))
        tap.delegate = self
        collection.addGestureRecognizer(tap)
    }

    func display(_ apps: [LCAppModel], hidden: [LCAppModel]?, skeletonCount: Int, footer: String,
                 headingCount: String, darkIcon: Bool, columns: Int, animateChanges: Bool) {
        var next: [[LCAppModel?]] = [apps]
        if let hidden {
            next.append(skeletonCount > 0 ? Array(repeating: nil, count: skeletonCount) : hidden)
        }
        let animate = animateChanges && collection.window != nil && !UIAccessibility.isReduceMotionEnabled
            && self.columns == columns && self.darkIcon == darkIcon && groups != next
        self.columns = columns
        self.darkIcon = darkIcon
        self.footer = footer
        self.headingCount = headingCount
        collection.dragInteractionEnabled = canEditLayout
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
            for case let label as LCAppGridLabel in collection.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionHeader)
                where label.sectionIndex == 0 {
                label.configure("lc.appList.myApps".loc, header: true, detail: headingCount)
            }
        }
    }

    private func section(_ index: Int, width: CGFloat) -> NSCollectionLayoutSection {
        let layout = LCAppGridLayout(columns: columns, width: width, isPad: collection.traitCollection.userInterfaceIdiom == .pad)
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(layout.rowHeight))
        let item = NSCollectionLayoutItem(layoutSize: size)
        let row = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitem: item, count: layout.columns)
        let section = NSCollectionLayoutSection(group: row)
        let inset = LCAppGridLayout.horizontalInset
        section.contentInsets = .init(top: 4, leading: inset, bottom: 0, trailing: inset)
        if index < 2 {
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
            view.sectionIndex = indexPath.section
            if indexPath.section == 0 {
                view.configure("lc.appList.myApps".loc, header: true, detail: headingCount)
            } else {
                view.configure("lc.appList.hiddenApps".loc, header: true)
            }
        } else {
            view.configure(footer, header: false)
            view.onTripleTap = { [weak self] in self?.controller?.unlockHiddenApps() }
        }
        return view
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let model = model(at: indexPath) else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "skeleton", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "icon", for: indexPath) as! LCAppIconCell
        cell.configure(model, darkIcon: darkIcon)
        cell.setEditingLayout(editingLayout)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard !editingLayout else { return }
        if let model = model(at: indexPath) {
            controller?.launch(model)
        } else {
            controller?.unlockHiddenApps()
        }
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
        for case let cell as LCAppIconCell in collection.visibleCells {
            cell.setEditingLayout(value)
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

    // Keep the drag local. Neither hidden app metadata nor a launch URL goes on the pasteboard.
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard canEditLayout, let model = model(at: indexPath), !model.isAppRunning, !model.isSigningInProgress else { return [] }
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
                groups[section].remove(at: source.item)
                groups[section].insert(app, at: target)
                collectionView.moveItem(at: source, to: destination)
            }
            controller?.sharedModel.gridOrder(hidden: section == 1).save(groups[section].compactMap { $0?.gridIdentifier })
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
    private let detailLabel = UILabel()
    var onTripleTap: (() -> Void)?
    var sectionIndex: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.numberOfLines = 0
        addSubview(label)
        addSubview(detailLabel)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            detailLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: label.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tripleTap))
        tap.numberOfTapsRequired = 3
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ text: String, header: Bool, detail: String? = nil) {
        label.text = text
        detailLabel.text = detail
        detailLabel.isHidden = detail == nil
        label.font = header ? UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 22))
                            : .preferredFont(forTextStyle: .body)
        label.textAlignment = header ? .natural : .center
        label.textColor = header ? .white : LCTitaniumPalette.secondaryText
        label.accessibilityTraits = header ? .header : .staticText
        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textAlignment = .natural
        detailLabel.textColor = LCTitaniumPalette.secondaryText
        isUserInteractionEnabled = !header
    }

    @objc private func tripleTap() {
        onTripleTap?()
    }
}
