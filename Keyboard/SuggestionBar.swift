import UIKit

protocol SuggestionBarDelegate: AnyObject {
    func suggestionBar(_ bar: SuggestionBar, didSelect item: SuggestionBar.Item)
}

final class SuggestionBar: UIView {
    struct Item: Equatable {
        enum Kind {
            /// A plain candidate.
            case normal
            /// What will be inserted automatically on space.
            case primary
            /// Keep exactly what was typed.
            case literal
        }
        var text: String
        var kind: Kind = .normal
    }

    weak var delegate: SuggestionBarDelegate?
    private var buttons: [UIButton] = []
    private var separators: [UIView] = []
    private let messageLabel = UILabel()

    var items: [Item] = [] {
        didSet { if items != oldValue { render() } }
    }

    /// Short notice shown in place of suggestions (for example a dictation hint).
    var message: String? {
        didSet { render() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for i in 0..<3 {
            let button = UIButton(type: .system)
            button.tag = i
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            addSubview(button)
            buttons.append(button)
        }
        for _ in 0..<2 {
            let line = UIView()
            line.backgroundColor = UIColor.label.withAlphaComponent(0.18)
            addSubview(line)
            separators.append(line)
        }
        messageLabel.textAlignment = .center
        messageLabel.font = .systemFont(ofSize: 14)
        messageLabel.textColor = .secondaryLabel
        messageLabel.adjustsFontSizeToFitWidth = true
        messageLabel.minimumScaleFactor = 0.7
        addSubview(messageLabel)
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width / 3
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(i) * w + 4, y: 0, width: w - 8, height: bounds.height)
        }
        for (i, line) in separators.enumerated() {
            line.frame = CGRect(x: CGFloat(i + 1) * w, y: 11, width: 1, height: bounds.height - 22)
        }
        messageLabel.frame = bounds.insetBy(dx: 12, dy: 0)
    }

    private func render() {
        let showMessage = message != nil
        messageLabel.text = message
        messageLabel.isHidden = !showMessage
        // Centre slot holds the first item, like the system keyboard.
        let order = [1, 0, 2]
        var slots: [Item?] = [nil, nil, nil]
        if let literal = items.first(where: { $0.kind == .literal }) {
            slots[0] = literal
            let rest = items.filter { $0.kind != .literal }
            if rest.count > 0 { slots[1] = rest[0] }
            if rest.count > 1 { slots[2] = rest[1] }
        } else {
            for (i, item) in items.prefix(3).enumerated() { slots[order[i]] = item }
        }
        for (i, button) in buttons.enumerated() {
            let item = showMessage ? nil : slots[i]
            button.isHidden = item == nil
            guard let item else { continue }
            let title = item.kind == .literal ? "“\(item.text)”" : item.text
            button.setTitle(title, for: .normal)
            button.setTitleColor(.label, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 17, weight: item.kind == .primary ? .semibold : .regular)
            button.accessibilityIdentifier = item.text
        }
        separators.forEach { $0.isHidden = showMessage || items.isEmpty }
        slotItems = slots
    }

    private var slotItems: [Item?] = [nil, nil, nil]

    @objc private func tapped(_ sender: UIButton) {
        guard slotItems.indices.contains(sender.tag), let item = slotItems[sender.tag] else { return }
        delegate?.suggestionBar(self, didSelect: item)
    }
}
