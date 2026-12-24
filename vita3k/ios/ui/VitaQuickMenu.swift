// Vita3K emulator project
// Copyright (C) 2026 Vita3K team
// SPDX-License-Identifier: GPL-2.0-or-later

import UIKit

/// The game that's running, for the quick menu's header (set when a Vita game launches)
enum VitaSession {
    static var title: String?
    /// its title ID (per-game control layouts)
    static var titleId: String?
    static var iconPath: String?
    static var gamePath: String?
    static var appVersion: String?
    static var performanceProfile: GamePerformanceProfile = .custom
    static var startedAt: Date?
}

/// The in-game quick menu, PS Vita and 3DS (HOME, or the controller's Home/PS button): a glass card over
/// the paused game. Its items are grouped in sections (one shown at a time), drawn as PS Vita bubbles.
/// - an action closes the menu, then runs
/// - a toggle (keepsOpen) runs in place and the menu shows its new state
/// - a setting with choices (game speed, frame generation) opens a list in the menu: a pick applies at
///   once and the list stays, so the player can try another without opening the menu again
/// Tapping outside, "Back to game" or HOME again closes it.
final class GameQuickMenuView: UIView {
    enum Section: Int, CaseIterable {
        case game, performance, tools, controls

        var title: String {
            switch self {
            case .game: L("Game")
            case .performance: L("Speed & performance")
            case .tools: L("Tools")
            case .controls: L("Controls & screens")
            }
        }

        var symbol: String {
            switch self {
            case .game: "gamecontroller.fill"
            case .performance: "speedometer"
            case .tools: "wand.and.stars"
            case .controls: "hand.tap.fill"
            }
        }
    }

    struct Item {
        let symbol: String
        let title: String
        var active = false
        var destructive = false
        var enabled = true
        var section: Section = .game
        /// the current value, under the title (a setting's choice)
        var value: String? = nil
        /// a setting: picked from these in the menu (choose gets the index)
        var choices: [String] = []
        var selectedChoice = -1
        var choose: ((Int) -> Void)? = nil
        /// a toggle: runs without closing the menu, which then shows the new state
        var keepsOpen = false
        let action: () -> Void
    }

    /// The section shown when the menu opens (the last one used)
    static var lastSection: Section = .game

    private let backdrop = UIVisualEffectView(effect: nil)
    private let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let gloss = CAGradientLayer()
    private let header = UIStackView()
    private let sectionBar = UIView()
    private let sectionScroll = UIScrollView()
    private let grid = UIStackView()
    private let tileScroll = UIScrollView()
    private let chooser = UIView()
    private let chooserTitle = UILabel()
    private let chooserList = UIStackView()
    private let chooserScroll = UIScrollView()
    private let resumeButton = UIButton(type: .system)
    private let onClose: () -> Void
    private let rebuild: (() -> [Item])?
    private var items: [Item]
    private var section: Section
    private var sectionButtons: [Section: UIButton] = [:]
    private var tiles: [UIView] = []
    private var columns = 0
    private var closing = false
    private var choosingTitle: String?

    /// paused: the player had paused the game; "Resume game" then runs `resume`
    /// title, iconPath, startedAt: the header (the running Vita game when not given)
    /// rebuild: the items as they are now (after a toggle or a choice); without it the menu keeps the first ones
    init(items: [Item], paused: Bool, title gameTitle: String? = nil, iconPath: String? = nil, startedAt: Date? = nil,
         detail: String? = nil, rebuild: (() -> [Item])? = nil, resume: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onClose = onClose
        self.rebuild = rebuild
        self.items = items
        let used = Set(items.map(\.section))
        section = used.contains(Self.lastSection) ? Self.lastSection : (Section.allCases.first { used.contains($0) } ?? .game)
        super.init(frame: .zero)

        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.3)
        addSubview(backdrop)
        backdrop.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(closeTapped)))

        card.layer.cornerRadius = 30
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.layer.borderWidth = 0.6
        card.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        // the PS Vita's glossy blue-black, under the blur
        gloss.colors = [UIColor(red: 0.16, green: 0.24, blue: 0.42, alpha: 0.55).cgColor,
                        UIColor(red: 0.04, green: 0.06, blue: 0.12, alpha: 0.35).cgColor]
        gloss.startPoint = CGPoint(x: 0.5, y: 0)
        gloss.endPoint = CGPoint(x: 0.5, y: 1)
        card.contentView.layer.insertSublayer(gloss, at: 0)
        addSubview(card)

        // Header: the game's icon, its name and how long this session has run
        let icon = UIImageView()
        icon.contentMode = .scaleAspectFill
        icon.layer.cornerRadius = 12
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        icon.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        if let path = iconPath ?? VitaSession.iconPath, !path.isEmpty { icon.image = UIImage(contentsOfFile: path) }
        icon.isHidden = icon.image == nil
        icon.widthAnchor.constraint(equalToConstant: 42).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 42).isActive = true

        let title = UILabel()
        title.text = gameTitle ?? VitaSession.title ?? L("Quick menu")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        let subtitle = UILabel()
        var line = detail ?? (paused ? L("Paused") : L("Paused while this menu is open"))
        if let started = startedAt ?? VitaSession.startedAt {
            let minutes = Int(Date().timeIntervalSince(started) / 60)
            if minutes >= 1 { line += " · " + String(format: L("%lld min this session"), minutes) }
        }
        subtitle.text = line
        subtitle.font = .systemFont(ofSize: 12.5, weight: .medium)
        subtitle.textColor = UIColor.white.withAlphaComponent(0.6)
        let titles = UIStackView(arrangedSubviews: [title, subtitle])
        titles.axis = .vertical
        titles.spacing = 2
        header.addArrangedSubview(icon)
        header.addArrangedSubview(titles)
        header.spacing = 12
        header.alignment = .center
        card.contentView.addSubview(header)

        var config = UIButton.Configuration.filled()
        config.title = paused ? L("Resume game") : L("Back to game")
        config.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        config.imagePadding = 7
        config.cornerStyle = .capsule
        config.baseBackgroundColor = Theme.accentUIColor
        config.baseForegroundColor = .white
        resumeButton.configuration = config
        resumeButton.addAction(UIAction { [weak self] _ in
            self?.close(then: paused ? resume : nil)
        }, for: .touchUpInside)
        card.contentView.addSubview(resumeButton)

        // Sections: capsules, the chosen one filled (as the PS Vita's selected tab)
        sectionScroll.showsHorizontalScrollIndicator = false
        sectionScroll.addSubview(sectionBar)
        card.contentView.addSubview(sectionScroll)
        for candidate in Section.allCases where used.contains(candidate) {
            let button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in self?.show(candidate) }, for: .touchUpInside)
            sectionButtons[candidate] = button
            sectionBar.addSubview(button)
        }
        sectionScroll.isHidden = sectionButtons.count < 2

        grid.axis = .vertical
        grid.spacing = 14
        tileScroll.contentInsetAdjustmentBehavior = .never
        tileScroll.showsVerticalScrollIndicator = false
        tileScroll.addSubview(grid)
        card.contentView.addSubview(tileScroll)

        // A setting's choices, in place of the bubbles
        chooser.isHidden = true
        chooserTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        chooserTitle.textColor = .white
        var done = UIButton.Configuration.plain()
        done.title = L("Done")
        done.baseForegroundColor = Theme.accentUIColor
        let doneButton = UIButton(configuration: done)
        doneButton.addAction(UIAction { [weak self] _ in self?.hideChooser() }, for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [chooserTitle, doneButton])
        bar.tag = 1
        chooser.addSubview(bar)
        chooserList.axis = .vertical
        chooserList.spacing = 6
        chooserScroll.addSubview(chooserList)
        chooser.addSubview(chooserScroll)
        card.contentView.addSubview(chooser)

        refreshSections()
        fillTiles()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Sections and bubbles

    private func show(_ next: Section) {
        guard next != section else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        section = next
        Self.lastSection = next
        hideChooser(animated: false)
        refreshSections()
        UIView.transition(with: tileScroll, duration: 0.18, options: .transitionCrossDissolve) {
            self.fillTiles()
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    private func refreshSections() {
        for (candidate, button) in sectionButtons {
            var config = candidate == section ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
            var title = AttributedString(candidate.title)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            config.attributedTitle = title
            config.image = UIImage(systemName: candidate.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
            config.imagePadding = 6
            config.cornerStyle = .capsule
            config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
            if candidate == section {
                config.baseBackgroundColor = .white
                config.baseForegroundColor = UIColor(red: 0.05, green: 0.08, blue: 0.16, alpha: 1)
            } else {
                config.baseForegroundColor = UIColor.white.withAlphaComponent(0.75)
                config.background.backgroundColor = UIColor.white.withAlphaComponent(0.08)
            }
            button.configuration = config
        }
    }

    private func fillTiles() {
        tiles = items.filter { $0.section == section }.map(bubble)
        columns = 0
        setNeedsLayout()
    }

    /// A PS Vita bubble: a round glossy icon, its name under it, and a setting's value under that
    private func bubble(_ item: Item) -> UIView {
        let size: CGFloat = 54
        let circle = UIView()
        circle.isUserInteractionEnabled = false
        circle.layer.cornerRadius = size / 2
        let fill = CAGradientLayer()
        let base: UIColor = item.destructive ? .systemRed : (item.active ? Theme.accentUIColor : UIColor(white: 0.22, alpha: 1))
        fill.colors = [base.withAlphaComponent(0.95).cgColor, base.withAlphaComponent(0.65).cgColor]
        fill.frame = CGRect(x: 0, y: 0, width: size, height: size)
        fill.cornerRadius = size / 2
        circle.layer.addSublayer(fill)
        // the bubble's shine
        let shine = CAGradientLayer()
        shine.colors = [UIColor.white.withAlphaComponent(0.35).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        shine.frame = CGRect(x: size * 0.14, y: 2, width: size * 0.72, height: size * 0.46)
        shine.cornerRadius = size * 0.23
        circle.layer.addSublayer(shine)
        circle.layer.borderWidth = 1
        circle.layer.borderColor = UIColor.white.withAlphaComponent(item.active ? 0.5 : 0.18).cgColor
        let glyph = UIImageView(image: UIImage(systemName: item.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)))
        glyph.tintColor = .white
        glyph.contentMode = .center
        glyph.frame = CGRect(x: 0, y: 0, width: size, height: size)
        circle.addSubview(glyph)
        circle.translatesAutoresizingMaskIntoConstraints = false
        circle.widthAnchor.constraint(equalToConstant: size).isActive = true
        circle.heightAnchor.constraint(equalToConstant: size).isActive = true
        if !item.choices.isEmpty {
            // a setting: a small chevron says it opens choices
            let badge = UIImageView(image: UIImage(systemName: "chevron.down.circle.fill"))
            badge.tintColor = .white
            badge.backgroundColor = UIColor(white: 0.1, alpha: 1)
            badge.layer.cornerRadius = 8
            badge.clipsToBounds = true
            badge.frame = CGRect(x: size - 16, y: size - 16, width: 16, height: 16)
            circle.addSubview(badge)
        }

        let label = UILabel()
        label.text = item.title
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = item.destructive ? UIColor.systemRed.withAlphaComponent(0.95) : .white
        label.textAlignment = .center
        label.numberOfLines = 2
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        var parts: [UIView] = [circle, label]
        if let value = item.value, !value.isEmpty {
            let detail = UILabel()
            detail.text = value
            detail.font = .systemFont(ofSize: 10.5, weight: .medium)
            detail.textColor = item.active ? Theme.accentUIColor.withAlphaComponent(0.95) : UIColor.white.withAlphaComponent(0.55)
            detail.textAlignment = .center
            detail.numberOfLines = 1
            detail.adjustsFontSizeToFitWidth = true
            detail.minimumScaleFactor = 0.75
            parts.append(detail)
        }
        let stack = UIStackView(arrangedSubviews: parts)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 5
        stack.isUserInteractionEnabled = false

        let button = UIControl()
        button.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: button.topAnchor),
            stack.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor),
        ])
        button.accessibilityLabel = item.value.map { "\(item.title), \($0)" } ?? item.title
        button.accessibilityTraits = .button
        button.isAccessibilityElement = true
        button.isEnabled = item.enabled
        button.alpha = item.enabled ? 1 : 0.35
        button.addAction(UIAction { [weak self, weak circle] _ in
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIView.animate(withDuration: 0.08, animations: { circle?.transform = CGAffineTransform(scaleX: 0.9, y: 0.9) }) { _ in
                UIView.animate(withDuration: 0.12) { circle?.transform = .identity }
            }
            self?.tapped(item)
        }, for: .touchUpInside)
        return button
    }

    private func tapped(_ item: Item) {
        if !item.choices.isEmpty {
            showChooser(for: item)
        } else if item.keepsOpen {
            item.action()
            reload()
        } else {
            close(then: item.action)
        }
    }

    /// The items again, as they are now (after a toggle or a choice changed something)
    private func reload() {
        guard let rebuild else { return }
        items = rebuild()
        fillTiles()
        // the same setting: by its title, else (a title that shows its value changed) by its icon
        if let choosingTitle,
           let item = items.first(where: { $0.title == choosingTitle && !$0.choices.isEmpty })
           ?? items.first(where: { $0.symbol == chooserSymbol && !$0.choices.isEmpty }) {
            fillChooser(item)
        }
        layoutIfNeeded()
    }

    // MARK: Choices

    private var chooserSymbol: String?

    private func showChooser(for item: Item) {
        choosingTitle = item.title
        chooserSymbol = item.symbol
        fillChooser(item)
        chooser.alpha = 0
        chooser.isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        UIView.animate(withDuration: 0.2) {
            self.chooser.alpha = 1
            self.tileScroll.alpha = 0
        }
    }

    private func fillChooser(_ item: Item) {
        chooserTitle.text = item.title
        chooserList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, choice) in item.choices.enumerated() {
            let selected = index == item.selectedChoice
            var config = UIButton.Configuration.filled()
            var title = AttributedString(choice)
            title.font = .systemFont(ofSize: 15, weight: selected ? .semibold : .regular)
            config.attributedTitle = title
            config.image = selected ? UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)) : nil
            config.imagePlacement = .trailing
            config.imagePadding = 8
            config.cornerStyle = .large
            config.baseBackgroundColor = selected ? Theme.accentUIColor.withAlphaComponent(0.85) : UIColor.white.withAlphaComponent(0.08)
            config.baseForegroundColor = .white
            config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .fill
            button.addAction(UIAction { [weak self] _ in
                UISelectionFeedbackGenerator().selectionChanged()
                item.choose?(index)
                self?.reload()
            }, for: .touchUpInside)
            chooserList.addArrangedSubview(button)
        }
    }

    private func hideChooser(animated: Bool = true) {
        guard !chooser.isHidden else { return }
        choosingTitle = nil
        chooserSymbol = nil
        let finish = {
            self.chooser.isHidden = true
            self.tileScroll.alpha = 1
        }
        if animated {
            UIView.animate(withDuration: 0.18, animations: {
                self.chooser.alpha = 0
                self.tileScroll.alpha = 1
            }, completion: { _ in finish() })
        } else {
            finish()
        }
    }

    // MARK: Layout

    /// Lays the bubbles out `count` to a row (the last row padded so every bubble keeps the same width)
    private func arrange(columns count: Int) {
        guard count != columns else { return }
        columns = count
        grid.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var row: UIStackView?
        for (index, tile) in tiles.enumerated() {
            if index % count == 0 {
                let next = UIStackView()
                next.spacing = 8
                next.distribution = .fillEqually
                next.alignment = .top
                grid.addArrangedSubview(next)
                row = next
            }
            row?.addArrangedSubview(tile)
        }
        if let row, !tiles.isEmpty, tiles.count % count != 0 {
            for _ in 0..<(count - tiles.count % count) { row.addArrangedSubview(UIView()) }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = bounds
        let safe = bounds.inset(by: safeAreaInsets).insetBy(dx: 16, dy: 12)
        let wide = safe.width > safe.height && safe.height < 500
        let width = min(safe.width, wide ? 660 : 520)
        let padding: CGFloat = wide ? 16 : 20
        let count = max(3, min(wide ? 6 : 4, Int((width - padding * 2 + 8) / 86)))
        arrange(columns: count)
        let rows = CGFloat(grid.arrangedSubviews.count)
        let rowHeight: CGFloat = 104
        let footer: CGFloat = wide ? 0 : 14 + 46
        let sectionsHeight: CGFloat = sectionScroll.isHidden ? 0 : 34 + 14
        let fixedHeight = padding * 2 + 42 + 14 + sectionsHeight + footer
        let gap = max(rows - 1, 0) * grid.spacing
        let gridHeight = rows * rowHeight + gap
        // the card keeps the same height across sections (the tallest one), so it doesn't jump
        let tallest = Section.allCases.map { candidate in
            let n = CGFloat(items.filter { $0.section == candidate }.count)
            let r = (n / CGFloat(count)).rounded(.up)
            return r * rowHeight + max(r - 1, 0) * grid.spacing
        }.max() ?? gridHeight
        let available = max(0, safe.height - fixedHeight)
        let contentHeight = min(max(tallest, 2 * rowHeight), available)
        let height = fixedHeight + contentHeight
        card.frame = CGRect(x: safe.midX - width / 2, y: safe.midY - height / 2, width: width, height: height)
        gloss.frame = card.bounds
        let inner = card.bounds.insetBy(dx: padding, dy: padding)
        if wide {
            let buttonWidth = min(170, inner.width * 0.32)
            header.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width - buttonWidth - 12, height: 42)
            resumeButton.frame = CGRect(x: inner.maxX - buttonWidth, y: inner.minY + 2, width: buttonWidth, height: 38)
        } else {
            header.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: 42)
        }
        var y = header.frame.maxY + 14
        if !sectionScroll.isHidden {
            sectionScroll.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: 34)
            // each as wide as its name; what's left of the row is shared out, and a row that's too long scrolls
            let buttons = Section.allCases.compactMap { sectionButtons[$0] }
            let widths = buttons.map { ceil($0.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 34)).width) }
            let spare = max(0, inner.width - widths.reduce(0, +) - 8 * CGFloat(buttons.count - 1)) / CGFloat(buttons.count)
            var x: CGFloat = 0
            for (button, width) in zip(buttons, widths) {
                button.frame = CGRect(x: x, y: 0, width: width + spare, height: 34)
                x += width + spare + 8
            }
            sectionBar.frame = CGRect(x: 0, y: 0, width: x - 8, height: 34)
            sectionScroll.contentSize = sectionBar.frame.size
            y += 34 + 14
        }
        tileScroll.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: contentHeight)
        grid.frame = CGRect(x: 0, y: 0, width: inner.width, height: gridHeight)
        tileScroll.contentSize = grid.bounds.size
        tileScroll.isScrollEnabled = gridHeight > contentHeight
        chooser.frame = tileScroll.frame
        if let bar = chooser.viewWithTag(1) {
            bar.frame = CGRect(x: 0, y: 0, width: chooser.bounds.width, height: 32)
        }
        chooserScroll.frame = CGRect(x: 0, y: 40, width: chooser.bounds.width, height: max(0, chooser.bounds.height - 40))
        let listHeight = chooserList.systemLayoutSizeFitting(CGSize(width: chooser.bounds.width, height: UIView.layoutFittingCompressedSize.height),
                                                             withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        chooserList.frame = CGRect(x: 0, y: 0, width: chooser.bounds.width, height: listHeight)
        chooserScroll.contentSize = chooserList.frame.size
        if !wide {
            resumeButton.frame = CGRect(x: inner.minX, y: tileScroll.frame.maxY + 14, width: inner.width, height: 46)
        }
    }

    func present(in host: UIView) {
        frame = host.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(self)
        layoutIfNeeded()
        card.alpha = 0
        card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94).translatedBy(x: 0, y: 12)
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.4) {
            self.backdrop.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            self.card.alpha = 1
            self.card.transform = .identity
        }
    }

    @objc private func closeTapped() { close() }

    /// Closes (the game resumes unless the player paused it), then runs `then`
    func close(then action: (() -> Void)? = nil) {
        guard !closing else { return }
        closing = true
        UIView.animate(withDuration: 0.18, animations: {
            self.backdrop.effect = nil
            self.backdrop.alpha = 0
            self.card.alpha = 0
            self.card.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
        }, completion: { _ in
            self.removeFromSuperview()
            self.onClose()
            action?()
        })
    }
}
