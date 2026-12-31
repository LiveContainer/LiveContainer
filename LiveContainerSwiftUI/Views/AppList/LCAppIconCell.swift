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
    var layout = LCAppListLayout.grid {
        didSet { setNeedsLayout() }
    }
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
        if layout == .list {
            let side = LCAppListCell.iconSide
            let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
            icon.frame = CGRect(x: rtl ? bounds.width - side : 0, y: bounds.midY - side / 2, width: side, height: side)
            let width = min(140, bounds.width * 0.45)
            let x = rtl ? icon.frame.minX - LCAppListCell.spacing - width : icon.frame.maxX + LCAppListCell.spacing
            caption.frame = CGRect(x: x, y: bounds.midY - 5, width: width, height: 10)
        } else {
            icon.frame = iconFrame(in: bounds)
            let width = floor(icon.bounds.width * 0.8)
            caption.frame = CGRect(x: floor((bounds.width - width) / 2), y: icon.frame.maxY + 9, width: width, height: 10)
        }
        icon.layer.cornerRadius = iconCornerRadius(icon.bounds.width)
    }
}

final class LCAppIconView: UIView {
    let imageView = UIImageView()
    private let badges = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = .secondarySystemBackground
        addSubview(imageView)
        addSubview(badges)
        badges.distribution = .fillEqually
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        imageView.frame = bounds
        imageView.layer.cornerRadius = iconCornerRadius(side)
        let badgeSize = min(21, max(15, round(side * 0.33)))
        let count = CGFloat(badges.arrangedSubviews.count)
        badges.spacing = count > 2 ? -round(badgeSize * 0.31) : 1
        let badgeWidth = badgeSize * count + badges.spacing * max(0, count - 1)
        badges.frame = CGRect(x: bounds.maxX + 4 - badgeWidth, y: bounds.maxY + 3 - badgeSize,
                              width: badgeWidth, height: badgeSize)
        for badge in badges.arrangedSubviews {
            badge.layer.cornerRadius = badgeSize / 2
            badge.layer.borderColor = UIColor.systemBackground.resolvedColor(with: traitCollection).cgColor
        }
    }

    func configure(_ model: LCAppModel, darkIcon: Bool) -> String {
        imageView.image = model.appInfo.iconIsDarkIcon(darkIcon) ?? UIImage(systemName: "app")
        badges.arrangedSubviews.forEach { $0.removeFromSuperview() }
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
        setNeedsLayout()
        return labels.joined(separator: ", ")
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
}

final class LCAppIconCell: UICollectionViewCell {
    private let icon = LCAppIconView()
    private let name = UILabel()
    private let signing = UIView()
    private let ring = CAShapeLayer()
    private let sector = CAShapeLayer()
    private var observation: AnyCancellable?
    private var status = ""
    private var editingLayout = false
    private var lifted = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        contentView.addSubview(icon)
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.85
        name.lineBreakMode = .byTruncatingTail
        contentView.addSubview(name)

        signing.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        signing.isUserInteractionEnabled = false
        icon.imageView.addSubview(signing)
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
        icon.imageView.image = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        icon.frame = iconFrame(in: bounds)
        let side = icon.bounds.width
        name.font = .systemFont(ofSize: width < 68 ? 11 : 13, weight: .regular)
        name.frame = CGRect(x: 1, y: icon.frame.maxY + 5, width: width - 2, height: 18)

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
        status = icon.configure(model, darkIcon: darkIcon)
        name.text = model.displayName
        accessibilityLabel = model.displayName
        updateSigning(model.isSigningInProgress, model.signProgress)
        observation = model.$isSigningInProgress.combineLatest(model.$signProgress)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active, progress in
                self?.updateSigning(active, progress)
            }
        setNeedsLayout()
    }

    private func updateSigning(_ active: Bool, _ progress: Double) {
        signing.isHidden = !active
        let fraction = min(1, max(0, progress))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sector.strokeEnd = fraction
        CATransaction.commit()
        accessibilityValue = active ? fraction.formatted(.percent.precision(.fractionLength(0))) : status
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
        UIBezierPath(roundedRect: icon.frame, cornerRadius: iconCornerRadius(icon.bounds.width))
    }
}
