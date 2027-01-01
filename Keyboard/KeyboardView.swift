import UIKit

enum ShiftState {
    case off, on, locked
}

enum KeyColors {
    private static func dynamic(dark: UIColor, light: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
    static let letter = dynamic(dark: UIColor(white: 1, alpha: 0.30), light: .white)
    static let special = dynamic(dark: UIColor(white: 1, alpha: 0.14),
                                 light: UIColor(red: 0.67, green: 0.70, blue: 0.75, alpha: 1))
    static let pressed = dynamic(dark: UIColor(white: 1, alpha: 0.52), light: UIColor(white: 0.80, alpha: 1))
    static let popup = dynamic(dark: UIColor(white: 0.42, alpha: 1), light: .white)
    static let accent = UIColor.systemBlue
    static let mic = UIColor.systemGreen
    static let micPressed = UIColor(red: 0.13, green: 0.55, blue: 0.25, alpha: 1)
}

protocol KeyboardViewDelegate: AnyObject {
    func keyboardView(_ view: KeyboardView, didCommit key: Key, at point: CGPoint?)
    func keyboardView(_ view: KeyboardView, moveCursorBy offset: Int)
    func keyboardViewDeleteWord(_ view: KeyboardView)
    func keyboardViewDidTouchDown(_ view: KeyboardView)
    func keyboardViewDidLayout(_ view: KeyboardView)
}

final class KeyCell: UIView {
    let key: Key
    private let plate = UIView()
    private let label = UILabel()
    private let icon = UIImageView()

    var isPressed = false {
        didSet { updateColor() }
    }

    init(key: Key) {
        self.key = key
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        plate.layer.cornerRadius = 6
        plate.layer.cornerCurve = .continuous
        plate.layer.shadowColor = UIColor.black.cgColor
        plate.layer.shadowOpacity = 0.25
        plate.layer.shadowRadius = 0
        plate.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(plate)
        label.textAlignment = .center
        label.textColor = .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        plate.addSubview(label)
        icon.contentMode = .center
        icon.tintColor = .label
        plate.addSubview(icon)
        updateColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var isLetterStyle: Bool {
        switch key.kind {
        case .character, .space: return true
        default: return false
        }
    }

    private func updateColor() {
        if key.kind == .mic {
            // The dictation key stands out from everything else.
            plate.backgroundColor = isPressed ? KeyColors.micPressed : KeyColors.mic
            icon.tintColor = .white
            return
        }
        plate.backgroundColor = isPressed ? KeyColors.pressed : (isLetterStyle ? KeyColors.letter : KeyColors.special)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        plate.frame = bounds.insetBy(dx: 3, dy: min(5, bounds.height * 0.1))
        label.frame = plate.bounds.insetBy(dx: 2, dy: 0)
        icon.frame = plate.bounds
    }

    func configure(shift: ShiftState, returnTitle: String) {
        var text: String?
        var symbol: String?
        var size: CGFloat = 16
        switch key.kind {
        case .character(let s):
            let isLetter = s.first?.isLetter == true
            text = (isLetter && shift != .off) ? s.uppercased() : s
            size = isLetter ? (shift == .off ? 25 : 23) : 22
        case .space: text = "space"
        case .returnKey: text = returnTitle
        case .page(let page):
            switch page {
            case .letters: text = "ABC"
            case .numbers: text = "123"
            case .symbols: text = "#+="
            }
        case .shift:
            switch shift {
            case .off: symbol = "shift"
            case .on: symbol = "shift.fill"
            case .locked: symbol = "capslock.fill"
            }
        case .backspace: symbol = "delete.left"
        case .globe: symbol = "globe"
        case .mic: symbol = "mic.fill"
        }
        label.text = text
        label.font = .systemFont(ofSize: size, weight: .regular)
        label.isHidden = text == nil
        icon.isHidden = symbol == nil
        if let symbol {
            icon.image = UIImage(systemName: symbol,
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular))
        }
    }
}

/// Strip of accented variants shown on long-press.
private final class AlternatesView: UIView {
    private var labels: [UILabel] = []
    let cellWidth: CGFloat = 38
    private(set) var items: [String] = []

    var selected = 0 {
        didSet {
            for (i, label) in labels.enumerated() {
                label.backgroundColor = i == selected ? KeyColors.accent : .clear
                label.textColor = i == selected ? .white : .label
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyColors.popup
        layer.cornerRadius = 9
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 0, height: 2)
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ items: [String], height: CGFloat) -> CGSize {
        self.items = items
        labels.forEach { $0.removeFromSuperview() }
        labels = items.enumerated().map { i, text in
            let label = UILabel(frame: CGRect(x: CGFloat(i) * cellWidth + 3, y: 3, width: cellWidth - 6, height: height - 6))
            label.text = text
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 24)
            label.layer.cornerRadius = 6
            label.layer.masksToBounds = true
            addSubview(label)
            return label
        }
        selected = 0
        isHidden = false
        return CGSize(width: CGFloat(items.count) * cellWidth, height: height)
    }
}

final class KeyboardView: UIView {
    weak var delegate: KeyboardViewDelegate?
    var resolver = TouchResolver()
    var letterPriors: [Character: Double] = [:]
    /// A word is in progress, so digits and symbols need a deliberate hit.
    var midWord = false
    /// What has been typed so far is already a common word.
    var wordComplete = false
    var showPopups = true
    /// Touches are fed in by the controller's catch-all listener instead.
    var externalTouches = false
    var allowAlternates = true
    var allowCursor = true

    var shiftState: ShiftState = .off {
        didSet { if shiftState != oldValue { configureCells() } }
    }
    var returnTitle = "return" {
        didSet { if returnTitle != oldValue { configureCells() } }
    }

    private(set) var frames: [KeyFrame] = []
    private var rows: [[Key]] = []
    private var cells: [KeyCell] = []

    /// Counts for the on-screen touch diagnostics.
    struct Stats {
        var down = 0, typed = 0, cancelled = 0, slid = 0, missed = 0
    }
    private(set) var stats = Stats() {
        didSet { onStats?(stats) }
    }
    var onStats: ((Stats) -> Void)?
    /// Diagnostics: one short entry per touch event. nil when not recording.
    var onEvent: ((String) -> Void)?

    private func name(_ index: Int) -> String {
        guard index < frames.count else { return "?" }
        switch frames[index].key.kind {
        case .character(let s): return s
        case .space: return "SP"
        case .backspace: return "BS"
        case .shift: return "SH"
        case .page: return "PG"
        case .returnKey: return "RT"
        case .globe: return "GL"
        case .mic: return "MC"
        }
    }

    /// Milliseconds between the finger event and this code seeing it.
    private func lag(_ touch: UITouch) -> Int {
        Int((ProcessInfo.processInfo.systemUptime - touch.timestamp) * 1000)
    }

    /// Touches a little above the top row still count as the top row.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        owns(point)
    }

    func owns(_ point: CGPoint) -> Bool {
        bounds.inset(by: UIEdgeInsets(top: -SuggestionBar.keyOverlap, left: 0, bottom: -4, right: 0)).contains(point)
    }

    private struct Track {
        var index: Int
        var start: CGPoint
        var began = Date()
        var upper = false
        var last: CGPoint
        var committed = false
        var cursorMode = false
        var anchorX: CGFloat = 0
        var showingAlternates = false
    }
    private var tracks: [ObjectIdentifier: Track] = [:]

    private let preview = UILabel()
    private let alternatesView = AlternatesView()
    private var repeatTimer: Timer?
    private var repeatCount = 0
    private var longPressTimer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        preview.textAlignment = .center
        preview.font = .systemFont(ofSize: 34)
        preview.textColor = .label
        preview.backgroundColor = KeyColors.popup
        preview.layer.cornerRadius = 9
        preview.layer.masksToBounds = true
        preview.isHidden = true
        addSubview(preview)
        addSubview(alternatesView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setRows(_ newRows: [[Key]]) {
        cancelAllTracks()
        rows = newRows
        cells.forEach { $0.removeFromSuperview() }
        cells = rows.joined().map { KeyCell(key: $0) }
        cells.forEach { insertSubview($0, at: 0) }
        configureCells()
        // Lay out now: a touch arriving before the next layout pass would find
        // no keys and be lost.
        setNeedsLayout()
        layoutIfNeeded()
    }

    private func configureCells() {
        cells.forEach { $0.configure(shift: shiftState, returnTitle: returnTitle) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        frames = LayoutEngine.frames(rows: rows, in: bounds.size)
        guard frames.count == cells.count else { return }
        for (cell, frame) in zip(cells, frames) { cell.frame = frame.frame }
        delegate?.keyboardViewDidLayout(self)
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !externalTouches { handleBegan(touches) }
    }

    func handleBegan(_ touches: Set<UITouch>) {
        for touch in touches {
            // A second finger landing commits the first: fast rollover typing.
            for id in Array(tracks.keys) { commitIfTypable(id) }

            let p = touch.location(in: self)
            stats.down += 1
            if frames.count != cells.count { layoutIfNeeded() }
            guard let index = resolver.resolve(point: p, frames: frames, priors: letterPriors, midWord: midWord,
                                               wordComplete: wordComplete),
                  index < cells.count else {
                stats.missed += 1
                onEvent?("d:MISS(\(Int(p.x)),\(Int(p.y)))")
                continue
            }
            let id = ObjectIdentifier(touch)
            if let onEvent {
                let f = frames[index].frame
                // Key, where on it (percent across, percent down), delivery lag.
                let px = Int((p.x - f.minX) / max(f.width, 1) * 100)
                let py = Int((p.y - f.minY) / max(f.height, 1) * 100)
                onEvent("d:\(name(index))@\(px),\(py)/\(lag(touch))ms\(tracks.isEmpty ? "" : "+\(tracks.count)")")
            }
            tracks[id] = Track(index: index, start: p, last: p)
            tracks[id]?.upper = shiftState != .off
            cells[index].isPressed = true
            delegate?.keyboardViewDidTouchDown(self)

            switch frames[index].key.kind {
            case .character:
                // Typed the moment the finger lands. Waiting for it to lift made
                // the keyboard feel late and lost the letter whenever iOS did not
                // report the lift cleanly.
                showPreview(for: index)
                commit(id, at: p)
                scheduleLongPress(id)
            case .backspace:
                commit(id, at: nil)
                startRepeat()
            case .shift, .page:
                commit(id, at: nil)
            default:
                break
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !externalTouches { handleMoved(touches) }
    }

    func handleMoved(_ touches: Set<UITouch>) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var track = tracks[id], track.index < frames.count else { continue }
            let p = touch.location(in: self)
            track.last = p

            if track.showingAlternates {
                let x = p.x - alternatesView.frame.minX
                let i = Int(x / alternatesView.cellWidth)
                alternatesView.selected = max(0, min(alternatesView.items.count - 1, i))
                tracks[id] = track
                continue
            }
            guard !track.committed else {
                tracks[id] = track
                continue
            }

            switch frames[track.index].key.kind {
            case .space:
                // Only a deliberate hold-and-drag moves the cursor; a quick thumb
                // that skids along the space bar is still a space.
                if allowCursor, !track.cursorMode, abs(p.x - track.start.x) > 24,
                   Date().timeIntervalSince(track.began) > 0.45 {
                    track.cursorMode = true
                    onEvent?("cursor-mode")
                    track.anchorX = p.x
                }
                if track.cursorMode {
                    let steps = Int((p.x - track.anchorX) / 9)
                    if steps != 0 {
                        track.anchorX += CGFloat(steps) * 9
                        delegate?.keyboardView(self, moveCursorBy: steps)
                    }
                }
            case .character:
                // A finger rolls as it presses. Stay on the key it landed on until
                // it is clearly on another one.
                let home = frames[track.index].frame
                let slack = home.width * 0.3
                if !home.insetBy(dx: -slack, dy: -slack).contains(p),
                   let index = resolver.resolve(point: p, frames: frames, priors: letterPriors, midWord: midWord,
                                               wordComplete: wordComplete),
                   index != track.index, index < cells.count, frames[index].key.character != nil {
                    stats.slid += 1
                    onEvent?("slide:\(name(index))")
                    track.start = p
                    cells[track.index].isPressed = false
                    cells[index].isPressed = true
                    track.index = index
                    showPreview(for: index)
                    scheduleLongPress(id)
                }
            default:
                break
            }
            tracks[id] = track
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !externalTouches { handleEnded(touches) }
    }

    func handleEnded(_ touches: Set<UITouch>) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let track = tracks[id] else {
                onEvent?("u:untracked")
                continue
            }
            onEvent?("u:\(name(track.index))/\(lag(touch))ms\(track.showingAlternates ? "ALT" : "")")
            if track.showingAlternates {
                let items = alternatesView.items
                let choice = items.indices.contains(alternatesView.selected) ? items[alternatesView.selected] : nil
                let changed = alternatesView.selected != 0
                finish(id)
                // The plain letter is already typed; swap it for the chosen variant.
                if let choice, changed {
                    delegate?.keyboardView(self, didCommit: Key(.backspace), at: nil)
                    delegate?.keyboardView(self, didCommit: Key(.character(choice)), at: nil)
                }
                continue
            }
            if !track.committed, !track.cursorMode {
                // Where the finger landed, not where it rolled to while lifting.
                commit(id, at: track.start)
            }
            finish(id)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if !externalTouches { handleCancelled(touches) }
    }

    func handleCancelled(_ touches: Set<UITouch>) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            stats.cancelled += 1
            onEvent?("x:\(tracks[id].map { name($0.index) } ?? "untracked")")
            // iOS cancels touches near the screen edges when it suspects a system
            // swipe. A finger that barely moved was a tap: keep the letter.
            if let track = tracks[id], !track.committed, !track.cursorMode, !track.showingAlternates,
               track.index < frames.count,
               abs(track.last.x - track.start.x) < 12, abs(track.last.y - track.start.y) < 12 {
                switch frames[track.index].key.kind {
                case .character, .space: commit(id, at: track.start)
                default: break
                }
            }
            finish(id)
        }
    }

    private func commitIfTypable(_ id: ObjectIdentifier) {
        guard let track = tracks[id], !track.committed, !track.cursorMode, !track.showingAlternates,
              track.index < frames.count else { return }
        switch frames[track.index].key.kind {
        case .character, .space:
            cells[track.index].isPressed = false
            hidePopups()
            commit(id, at: track.start)
        default:
            break
        }
    }

    private func commit(_ id: ObjectIdentifier, at point: CGPoint?) {
        guard var track = tracks[id], !track.committed, track.index < frames.count else { return }
        track.committed = true
        tracks[id] = track
        switch frames[track.index].key.kind {
        case .character, .space: stats.typed += 1
        default: break
        }
        // The delegate may swap the rows (page key), which clears `tracks`.
        delegate?.keyboardView(self, didCommit: frames[track.index].key, at: point)
    }

    private func finish(_ id: ObjectIdentifier) {
        guard let track = tracks.removeValue(forKey: id) else { return }
        if track.index < cells.count { cells[track.index].isPressed = false }
        if track.index < frames.count, frames[track.index].key.kind == .backspace { stopRepeat() }
        // A newer finger may already be showing its own key; leave that alone.
        if tracks.isEmpty || track.showingAlternates { hidePopups() }
    }

    private func cancelAllTracks() {
        tracks.removeAll()
        cells.forEach { $0.isPressed = false }
        stopRepeat()
        hidePopups()
    }

    // MARK: Popups

    private func displayText(_ index: Int) -> String? {
        guard let s = frames[index].key.character else { return nil }
        return (s.first?.isLetter == true && shiftState != .off) ? s.uppercased() : s
    }

    private func showPreview(for index: Int) {
        alternatesView.isHidden = true
        guard showPopups, let text = displayText(index) else { return }
        let f = frames[index].frame
        let width = max(f.width + 10, 46)
        let height = f.height + 6
        var x = f.midX - width / 2
        x = max(2, min(bounds.width - width - 2, x))
        preview.frame = CGRect(x: x, y: f.minY - height + 4, width: width, height: height)
        preview.text = text
        preview.isHidden = false
        bringSubviewToFront(preview)
    }

    private func hidePopups() {
        preview.isHidden = true
        alternatesView.isHidden = true
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    private func scheduleLongPress(_ id: ObjectIdentifier) {
        longPressTimer?.invalidate()
        guard allowAlternates else { return }
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.showAlternates(id)
        }
    }

    private func showAlternates(_ id: ObjectIdentifier) {
        guard var track = tracks[id], !track.showingAlternates, track.index < frames.count,
              let base = frames[track.index].key.character else { return }
        let extra = LayoutEngine.alternates(for: base)
        guard !extra.isEmpty else { return }
        let upper = base.first?.isLetter == true && track.upper
        let items = ([base] + extra).map { upper ? $0.uppercased() : $0 }
        let f = frames[track.index].frame
        let size = alternatesView.show(items, height: f.height + 4)
        var x = f.minX - 3
        x = max(2, min(bounds.width - size.width - 2, x))
        alternatesView.frame = CGRect(x: x, y: f.minY - size.height + 2, width: size.width, height: size.height)
        bringSubviewToFront(alternatesView)
        preview.isHidden = true
        track.showingAlternates = true
        tracks[id] = track
        delegate?.keyboardViewDidTouchDown(self)
    }

    // MARK: Backspace repeat

    private func startRepeat() {
        stopRepeat()
        repeatCount = 0
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.repeatCount += 1
                if self.repeatCount > 16 {
                    // Held for a while: delete whole words, a little slower.
                    if self.repeatCount % 3 == 0 { self.delegate?.keyboardViewDeleteWord(self) }
                } else {
                    self.delegate?.keyboardView(self, didCommit: Key(.backspace), at: nil)
                }
            }
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }
}
