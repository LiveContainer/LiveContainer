import Combine
import UIKit

final class LCAppListCell: UICollectionViewListCell, UIGestureRecognizerDelegate {
    static let iconSide: CGFloat = 56
    static let spacing: CGFloat = 12

    static func rowHeight(for traits: UITraitCollection) -> CGFloat {
        let styles: [UIFont.TextStyle] = [.headline, .subheadline, .caption1]
        let textHeight = styles.reduce(CGFloat.zero) {
            $0 + ceil(UIFont.preferredFont(forTextStyle: $1, compatibleWith: traits).lineHeight)
        }
        return max(iconSide, textHeight + 2) + 16
    }

    private let icon = LCAppIconView()
    private let name = UILabel()
    private let version = UILabel()
    private let container = UILabel()
    private let remark = UILabel()
    private let launch = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let doubleTap = UITapGestureRecognizer()
    private var observation: AnyCancellable?
    var onLaunch: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        name.font = .preferredFont(forTextStyle: .headline)
        version.font = .preferredFont(forTextStyle: .subheadline)
        version.textColor = .secondaryLabel
        container.font = .preferredFont(forTextStyle: .caption2)
        container.textColor = .secondaryLabel
        remark.font = .preferredFont(forTextStyle: .caption2)
        remark.textColor = .secondaryLabel
        
        for label in [name, version, remark, container] {
            label.adjustsFontForContentSizeCategory = true
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let details = UIStackView(arrangedSubviews: [name, version, remark, container])
        details.axis = .vertical
        details.spacing = 1

        var configuration = UIButton.Configuration.tinted()
        configuration.title = "lc.appBanner.run".loc
        configuration.cornerStyle = .capsule
        configuration.buttonSize = .small
        configuration.contentInsets = .init(top: 7, leading: 15, bottom: 7, trailing: 15)
        launch.configuration = configuration
        launch.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        launch.addAction(UIAction { [weak self] _ in self?.onLaunch?() }, for: .primaryActionTriggered)
        // Keep the localized title in the layout while the spinner replaces it visually.
        spinner.translatesAutoresizingMaskIntoConstraints = false
        launch.addSubview(spinner)

        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(openSettings))
        doubleTap.delegate = self
        contentView.addGestureRecognizer(doubleTap)

        let row = UIStackView(arrangedSubviews: [icon, details, launch])
        row.alignment = .center
        row.spacing = Self.spacing
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let separator = UIView()
        separator.backgroundColor = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(separator)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: launch.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: launch.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Self.iconSide),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: details.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / traitCollection.displayScale)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        observation = nil
        onLaunch = nil
        onOpenSettings = nil
        icon.imageView.image = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.view?.isDescendant(of: launch) != true
    }

    @objc private func openSettings() {
        onOpenSettings?()
    }

    func configure(_ model: LCAppModel, darkIcon: Bool) {
        name.text = model.displayName
        name.accessibilityValue = icon.configure(model, darkIcon: darkIcon)
        version.text = "\(model.version) - \(model.bundleIdentifier)"
        update(container: model.uiSelectedContainer, remark: model.uiRemark, running: model.isAppRunning, signing: model.isSigningInProgress)
        observation = model.$uiSelectedContainer.combineLatest(model.$uiRemark, model.$isAppRunning, model.$isSigningInProgress)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] container, remark, running, signing in
                self?.update(container: container, remark:remark, running: running, signing: signing)
            }
    }

    private func update(container: LCContainer?, remark: String?, running: Bool, signing: Bool) {
        self.container.text = container?.name ?? "lc.appBanner.noDataFolder".loc
        self.remark.text = remark
        launch.isEnabled = !running && !signing
        launch.titleLabel?.alpha = signing ? 0 : 1
        if signing {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
        launch.accessibilityLabel = signing ? "lc.appList.signing".loc : "lc.appBanner.run".loc
    }

    func setEditingLayout(_ editing: Bool) {
        doubleTap.isEnabled = !editing
        accessibilityLabel = editing ? name.text : nil
        launch.isHidden = editing
        accessories = editing ? [.reorder(displayed: .always)] : []
    }
}
