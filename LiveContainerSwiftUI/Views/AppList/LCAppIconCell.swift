import Combine
import UIKit

private func iconFrame(in bounds: CGRect) -> CGRect {
    let side = max(1, bounds.height - LCAppGridLayout.captionAndSpacing)
    return CGRect(x: floor((bounds.width - side) / 2), y: 8, width: side, height: side)
}

private func iconCornerRadius(_ side: CGFloat) -> CGFloat {
    if #available(iOS 26.0, *) {
        // The former banner used a continuous 16-point corner on a 60-point icon.
        return side * 16 / 60
    }
    return side * 0.225
}

// A locked item never receives an app model, icon or accessibility label containing its name.
final class LCAppSkeletonCell: UICollectionViewCell {
    private let icon = UIView()
    private let caption = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "lc.appList.hiddenApps".loc
        accessibilityValue = "lc.appList.locked".loc
        icon.backgroundColor = .systemGray5
        icon.layer.cornerCurve = .continuous
        caption.backgroundColor = .systemGray5
        caption.layer.cornerRadius = 5
        contentView.addSubview(icon)
        contentView.addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = iconFrame(in: bounds)
        icon.layer.cornerRadius = iconCornerRadius(icon.bounds.width)
        let width = floor(icon.bounds.width * 0.8)
        caption.frame = CGRect(x: floor((bounds.width - width) / 2), y: icon.frame.maxY + 9, width: width, height: 10)
    }
}

final class LCAppIconCell: UICollectionViewCell {
    private let icon = UIImageView()
    private let name = UILabel()
    private let lastUsedLabel = UILabel()
    private let badges = UIStackView()
    private let signing = UIView()
    private let ring = CAShapeLayer()
    private let sector = CAShapeLayer()
    private var observation: AnyCancellable?
    private var status = ""
    private var lastUsed = ""
    private var editingLayout = false
    private var lifted = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        icon.contentMode = .scaleAspectFit
        icon.clipsToBounds = true
        icon.layer.cornerCurve = .continuous
        icon.backgroundColor = .secondarySystemBackground
        contentView.addSubview(icon)
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.85
        name.lineBreakMode = .byTruncatingTail
        contentView.addSubview(name)
        lastUsedLabel.textAlignment = .center
        lastUsedLabel.font = .systemFont(ofSize: 10, weight: .regular)
        lastUsedLabel.textColor = LCTitaniumPalette.secondaryText
        lastUsedLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(lastUsedLabel)
        contentView.addSubview(badges)

        signing.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        signing.isUserInteractionEnabled = false
        icon.addSubview(signing)
        for layer in [ring, sector] {
            layer.fillColor = nil
            layer.strokeColor = UIColor.white.cgColor
            signing.layer.addSublayer(layer)
        }
        ring.lineWidth = 1.5
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        observation = nil
        lifted = false
        setEditingLayout(false)
        icon.image = nil
        lastUsedLabel.text = nil
        lastUsedLabel.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        icon.frame = iconFrame(in: bounds)
        let side = icon.bounds.width
        icon.layer.cornerRadius = iconCornerRadius(side)
        name.font = .systemFont(ofSize: width < 68 ? 11 : 13, weight: .regular)
        name.frame = CGRect(x: 1, y: icon.frame.maxY + 5, width: width - 2, height: 18)
        lastUsedLabel.frame = CGRect(x: 2, y: name.frame.maxY, width: width - 4, height: 14)

        let badgeSize = min(21, max(15, round(side * 0.33)))
        let count = CGFloat(badges.arrangedSubviews.count)
        badges.spacing = count > 2 ? -round(badgeSize * 0.31) : 1
        let badgeWidth = badgeSize * count + badges.spacing * max(0, count - 1)
        badges.frame = CGRect(x: icon.frame.maxX + 4 - badgeWidth, y: icon.frame.maxY + 3 - badgeSize,
                              width: badgeWidth, height: badgeSize)
        for badge in badges.arrangedSubviews {
            badge.layer.cornerRadius = badgeSize / 2
            badge.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        }

        signing.frame = icon.bounds
        let radius = side * 0.32
        let center = CGPoint(x: side / 2, y: side / 2)
        let fillRadius = max(0, radius - 3)
        ring.path = circle(center, radius: radius)
        sector.lineWidth = fillRadius
        sector.path = circle(center, radius: fillRadius / 2)
    }

    private func circle(_ center: CGPoint, radius: CGFloat) -> CGPath {
        UIBezierPath(arcCenter: center, radius: radius, startAngle: -.pi / 2,
                     endAngle: 1.5 * .pi, clockwise: true).cgPath
    }

    func configure(_ model: LCAppModel, darkIcon: Bool) {
        icon.image = model.appInfo.iconIsDarkIcon(darkIcon) ?? UIImage(systemName: "app")
        name.text = model.displayName
        accessibilityLabel = model.displayName
        let now = Date()
        if let date = model.appInfo.lastLaunched, date.timeIntervalSince1970 > 0, date <= now {
            lastUsed = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
            lastUsedLabel.text = lastUsed
            lastUsedLabel.isHidden = false
        } else {
            lastUsed = ""
            lastUsedLabel.text = nil
            lastUsedLabel.isHidden = true
        }
        badges.arrangedSubviews.forEach { $0.removeFromSuperview() }
        badges.distribution = .fillEqually
        var labels = [String]()
        if model.uiIsShared {
            addBadge("arrowshape.turn.up.left.fill", color: UIColor(named: "BadgeColor") ?? .systemOrange)
            labels.append("lc.appList.shared".loc)
        }
        if model.uiIsJITNeeded {
            addBadge("bolt.fill", color: UIColor(named: "JITBadgeColor") ?? .systemPurple)
            labels.append("JIT")
        }
        if model.uiIs32bit {
            addBadge(nil, color: UIColor(named: "32BitBadgeColor") ?? .systemBlue)
            labels.append("32-bit")
        }
        if model.uiIsLocked {
            addBadge("lock.fill", color: .systemIndigo)
            labels.append("lc.appList.locked".loc)
        }
        status = labels.joined(separator: ", ")
        updateSigning(model.isSigningInProgress, model.signProgress)
        observation = model.$isSigningInProgress.combineLatest(model.$signProgress)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active, progress in
                self?.updateSigning(active, progress)
            }
        setNeedsLayout()
    }

    private func addBadge(_ symbol: String?, color: UIColor) {
        let badge = UILabel()
        badge.backgroundColor = color
        badge.textColor = .white
        badge.textAlignment = .center
        badge.font = .systemFont(ofSize: 9, weight: .bold)
        badge.clipsToBounds = true
        badge.layer.borderWidth = 1
        if let symbol {
            let attachment = NSTextAttachment()
            let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
            attachment.image = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            badge.attributedText = NSAttributedString(attachment: attachment)
        } else {
            badge.text = "32"
        }
        badges.addArrangedSubview(badge)
    }

    private func updateSigning(_ active: Bool, _ progress: Double) {
        signing.isHidden = !active
        let fraction = min(1, max(0, progress))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sector.strokeEnd = fraction
        CATransaction.commit()
        let details = [status, lastUsed].filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityValue = active ? fraction.formatted(.percent.precision(.fractionLength(0))) : details
    }

    override var isHighlighted: Bool {
        didSet { icon.alpha = isHighlighted ? 0.65 : 1 }
    }

    func setEditingLayout(_ editing: Bool) {
        editingLayout = editing
        let key = "LCEditLayout"
        guard editing, !UIAccessibility.isReduceMotionEnabled, !lifted else {
            contentView.layer.removeAnimation(forKey: key)
            return
        }
        guard contentView.layer.animation(forKey: key) == nil else { return }
        let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        rotation.values = [-0.032, 0.032, -0.032]
        rotation.duration = 0.32
        rotation.beginTime = CACurrentMediaTime() - .random(in: 0...rotation.duration)
        rotation.repeatCount = .infinity
        contentView.layer.add(rotation, forKey: key)
    }

    override func dragStateDidChange(_ dragState: UICollectionViewCell.DragState) {
        super.dragStateDidChange(dragState)
        lifted = dragState != .none
        setEditingLayout(editingLayout)
    }

    var previewPath: UIBezierPath {
        UIBezierPath(roundedRect: icon.frame, cornerRadius: icon.layer.cornerRadius)
    }
}
