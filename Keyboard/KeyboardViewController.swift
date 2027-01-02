import UIKit
import UIKit.UIGestureRecognizerSubclass
import AudioToolbox
import os

/// Sees every touch anywhere on the keyboard, whichever view it lands on, and
/// never claims one: it only listens.
final class TouchListener: UIGestureRecognizer {
    var onBegan: ((Set<UITouch>) -> Void)?
    var onMoved: ((Set<UITouch>) -> Void)?
    var onEnded: ((Set<UITouch>) -> Void)?
    var onCancelled: ((Set<UITouch>) -> Void)?
    private var active = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        active += touches.count
        onBegan?(touches)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        onMoved?(touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        onEnded?(touches)
        finish(touches.count)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        onCancelled?(touches)
        finish(touches.count)
    }

    private func finish(_ count: Int) {
        active -= count
        if active <= 0 {
            active = 0
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        active = 0
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

final class KeyboardViewController: UIInputViewController {
    private let listener = TouchListener()
    private var settings = KeyboardSettings.load()
    private let suggestionBar = SuggestionBar()
    private let keyboardView = KeyboardView()
    private var dictMode: DictationOverlay.Mode = .hidden {
        didSet { if dictMode != oldValue { renderDictation() } }
    }
    /// Extra detail while listening, for diagnostics.
    private var dictNote: String? {
        didSet { if dictNote != oldValue, dictMode == .listening { renderDictation() } }
    }
    private var dictMessage: String?
    /// Words of the current recording that are already the user's own text.
    private var liveSkipWords: Int {
        get { KeyboardViewController.live.skipWords }
        set { KeyboardViewController.live.skipWords = newValue }
    }
    private var liveSeenWords: Int {
        get { KeyboardViewController.live.seenWords }
        set { KeyboardViewController.live.seenWords = newValue }
    }
    /// A recording whose text is already in place; late copies of it are ignored.
    private var finishedSession: String? {
        get { KeyboardViewController.live.finished }
        set { KeyboardViewController.live.finished = newValue }
    }

    /// Dictation shows in the bar: the mic turns into a red stop button and the
    /// keys stay usable.
    private func renderDictation() {
        var message: String?
        switch dictMode {
        case .hidden: break
        case .starting: message = "Starting…"
        // Nothing over the suggestions while recording: the red button says it.
        case .listening: break
        case .transcribing: message = "Transcribing…"
        case .failed(let error): message = error
        }
        suggestionBar.recording = dictMode == .listening
        if suggestionBar.message == dictMessage || dictMessage == nil { suggestionBar.message = message }
        dictMessage = message
        if case .failed = dictMode, let shown = message {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.dictMessage == shown, self.suggestionBar.message == shown else { return }
                self.suggestionBar.message = nil
                self.dictMessage = nil
            }
        }
    }
    private var heightConstraint: NSLayoutConstraint?
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?

    private var lexicon: Lexicon?
    private var corrector: Autocorrector?
    private var geometry: KeyGeometry?
    private var aim = AimModel.load()

    /// Key centres moved to where this person lands, for judging typos.
    private var aimedGeometry: KeyGeometry? {
        guard settings.smartTouch, var g = geometry else { return geometry }
        for (letter, shift) in aim.offsets {
            guard let b = letter.asciiValue, let c = g.centers[b] else { continue }
            g.centers[b] = CGPoint(x: c.x + shift.x * g.keyWidth, y: c.y + shift.y * g.keyHeight)
        }
        return g
    }

    /// A word came out as a real word: each tap shows where that letter gets hit.
    private func learnAim(typed: String, meant: String) {
        guard settings.smartTouch, let g = geometry, g.keyWidth > 0, g.keyHeight > 0 else { return }
        let letters = Array(meant.lowercased())
        guard letters.count > 1, letters.count == typed.count, letters.count == currentTouches.count else { return }
        var changed = false
        for (i, letter) in letters.enumerated() {
            guard let touch = currentTouches[i], let b = letter.asciiValue, let c = g.centers[b] else { continue }
            if aim.add(letter, dx: Double((touch.x - c.x) / g.keyWidth), dy: Double((touch.y - c.y) / g.keyHeight)) {
                changed = true
            }
        }
        guard changed else { return }
        aim.save()
        keyboardView.resolver.aim = aim.offsets
    }
    private let workQueue = DispatchQueue(label: "app.lazykeyboard.autocorrect", qos: .userInitiated)
    private lazy var textChecker = UITextChecker()
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    // Typing state
    private var page: KeyboardPage = .letters
    private var shift: ShiftState = .off
    private var lastShiftTap = Date.distantPast
    private var lastSpace = Date.distantPast
    /// The word being typed, exactly as inserted, plus where each letter was tapped.
    private var currentWord = ""
    private var currentTouches: [CGPoint?] = []
    private var pending: CorrectionResult?
    private var pendingWord = ""
    private var generation = 0
    private var suppressAutocorrect = false
    private var lastAutocorrect: (original: String, replacement: String)?
    /// The last word autocorrect changed, as it was typed, and when.
    private var recentFix: (typed: String, date: Date)?
    /// This keyboard saw a recording running, so its result belongs here.
    private var awaitingResult: Bool {
        get { KeyboardViewController.live.awaiting }
        set { KeyboardViewController.live.awaiting = newValue }
    }
    /// A "." was typed straight after a word, and only letters since.
    private var dotJoin = false
    private var systemKnownCache: [String: Bool] = [:]
    /// Words kept exactly as typed. A new key: the old list filled up with typos
    /// that were learned whenever a correction was undone.
    private var learnedWords = Set(UserDefaults.standard.stringArray(forKey: "learnedWords2") ?? [])

    // Dictation state
    private var startTimeout: Timer?
    private var pollTimer: Timer?
    /// iOS keeps old keyboard instances alive after you switch keyboards or apps.
    /// Only the one on screen may react to dictation, or a hidden one swallows the text.
    /// The keyboard the user is looking at. iOS keeps old instances alive and does
    /// not reliably tell one when it comes back, so anything that proves this one
    /// is in use (appearing, a touch, a text change) claims the role.
    private static weak var active: KeyboardViewController?
    private var predictions: [String] = []
    /// Live dictation: the recording being typed out, and exactly what this
    /// keyboard has put in the text field for it so far.
    private var liveSession: String? {
        get { KeyboardViewController.live.session }
        set { KeyboardViewController.live.session = newValue }
    }
    private var liveInserted: String {
        get { KeyboardViewController.live.inserted }
        set { KeyboardViewController.live.inserted = newValue }
    }
    private var liveLead: String {
        get { KeyboardViewController.live.lead }
        set { KeyboardViewController.live.lead = newValue }
    }
    /// The text changed under us (the user typed or moved the cursor): hands off.
    private var liveBroken = false
    /// The user closed the dictation panel: keep it closed, and drop whatever
    /// that recording produces, until the app is idle again or the mic is tapped.
    private var dictationDismissed = false
    /// When this keyboard last changed the text itself.
    private var lastOwnEdit = Date.distantPast
    /// Newest suggestion request, readable from the worker queue so stale
    /// requests are skipped instead of queuing up behind fast typing.
    private let newestRequest = RequestCounter()
    /// Spell checker used only on the worker queue.
    private let backgroundChecker = UITextChecker()
    private let debugLabel = UILabel()
    private var statsLine = ""
    /// Diagnostics: every key exactly as pressed, before autocorrect. "_" is
    /// space, "<" is delete, "[was>now]" is a correction.
    private var keyLog = ""

    /// Diagnostics: every touch, insert and delete with timing, pasted into the
    /// text field by holding the mic button.
    /// Shared by every instance: iOS makes a new keyboard object whenever the
    /// text field is refocused, which would otherwise lose the log.
    private static var events: [String] = []

    /// Where the current dictation stands. Shared for the same reason: a new
    /// keyboard object mid-dictation must still know which text it typed live,
    /// or the final pass is pasted as a second copy.
    private struct LiveState: Codable {
        /// The recording this keyboard asked for and types the words of.
        var recording: String?
        /// When the mic key was last tapped to start one.
        var asked: Date?
        /// The keyboard went off screen during the recording.
        var hidden = false
        var skipWords = 0
        var seenWords = 0
        var finished: String?
        var awaiting = false
        var session: String?
        var inserted = ""
        var lead = ""
        /// The text box the recording was started in, and whether the keyboard
        /// has since turned up in a different one.
        var document: UUID?
        var moved = false
        /// Times in a row the text box was found empty under the live text.
        var emptyChecks = 0
    }

    /// Notes which text box a recording belongs to, and spots a move to another.
    private func trackDocument() {
        let here = textDocumentProxy.documentIdentifier
        guard awaitingResult, !KeyboardViewController.live.moved,
              KeyboardViewController.live.document != here else { return }
        // A different chat or field: nothing said so far belongs in it.
        KeyboardViewController.live.moved = true
        liveSkipWords = max(liveSkipWords, liveSeenWords)
        liveInserted = ""
        record("  dict moved to another text box")
    }

    /// Whether the recording now running is this keyboard's to type: the one it
    /// has been typing, or the one that started right after its mic key was
    /// tapped. Any other (started from the app, or left running from a chat
    /// that has gone) is never typed anywhere.
    private func claimRecording(_ status: DictationStatus) -> Bool {
        guard let id = status.recording else { return false }
        if KeyboardViewController.live.recording == id { return true }
        guard let asked = KeyboardViewController.live.asked, Date().timeIntervalSince(asked) < 180 else {
            return false
        }
        endLive()
        KeyboardViewController.live.recording = id
        KeyboardViewController.live.asked = nil
        KeyboardViewController.live.document = textDocumentProxy.documentIdentifier
        KeyboardViewController.live.moved = false
        KeyboardViewController.live.hidden = false
        awaitingResult = true
        record("  dict recording claimed")
        return true
    }

    /// The text typed live is still right before the cursor.
    private func liveTextIntact() -> Bool {
        let shown = KeyboardViewController.plainQuotes(textDocumentProxy.documentContextBeforeInput ?? "")
        let typed = KeyboardViewController.plainQuotes(liveInserted)
        return !shown.isEmpty && (shown.count >= typed.count ? shown.hasSuffix(typed) : typed.hasSuffix(shown))
    }

    /// Kept in the shared container as well as in memory: iOS often restarts
    /// the keyboard when the app behind it changes screens, and a fresh one must
    /// not take a running recording for its own.
    private static let liveFile = "dictation-keyboard.json"
    private static var live: LiveState = SharedStore.read(LiveState.self, from: liveFile) ?? LiveState() {
        didSet {
            guard !liveSavePending else { return }
            liveSavePending = true
            DispatchQueue.main.async { saveLive() }
        }
    }
    private static var liveSavePending = false
    private static func saveLive() {
        liveSavePending = false
        SharedStore.write(live, to: liveFile)
    }
    private static var lastEvent = ProcessInfo.processInfo.systemUptime

    private func record(_ entry: String) {
        guard settings.touchDebug else { return }
        let now = ProcessInfo.processInfo.systemUptime
        KeyboardViewController.events.append("\(Int((now - KeyboardViewController.lastEvent) * 1000)) \(entry)")
        KeyboardViewController.lastEvent = now
        if KeyboardViewController.events.count > 500 { KeyboardViewController.events.removeFirst(KeyboardViewController.events.count - 500) }
    }

    /// Checks the app really holds the word this keyboard thinks it typed.
    private func checkSync() {
        guard settings.touchDebug, !currentWord.isEmpty else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if !before.hasSuffix(currentWord) {
            record("!APP-HAS:\"\(before.suffix(12))\" KB-TYPED:\"\(currentWord)\"")
        }
    }

    private func pasteReport() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let free = os_proc_available_memory() / 1_048_576
        let up = Int(Date().timeIntervalSince(KeyboardViewController.processStart))
        let text = "[LK \(version) | \(statsLine) | up \(up)s \(free)MB | lexicon \(corrector == nil ? "no" : "yes")]\n"
            + "aim " + aim.summary + "\n" + viewStack() + "\n"
            + KeyboardViewController.events.joined(separator: "\n") + "\n[end]"
        KeyboardViewController.events.removeAll()
        commitWord()
        textDocumentProxy.insertText("\n" + text + "\n")
        resetWord()
    }

    private func click(_ sound: SystemSoundID) {
        if settings.keySounds, hasFullAccess { AudioServicesPlaySystemSound(sound) }
    }

    private func log(_ entry: String) {
        guard settings.touchDebug else { return }
        record("  ins " + entry)
        keyLog = String((keyLog + entry).suffix(46))
        renderDebug()
    }

    private func renderDebug() {
        guard !debugLabel.isHidden else { return }
        debugLabel.text = statsLine + "\n" + keyLog
    }
    private static let processStart = Date()
    private var observers: [NSObjectProtocol] = []

    private let barHeight: CGFloat = 42
    private let sideInset: CGFloat = 58

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        _ = KeyboardViewController.processStart
        // iOS only hands a keyboard the touches that land on something it has
        // drawn. Fully clear areas (the gaps between keys) let the tap fall through
        // to the app behind, so it never arrives. A faint fill, too weak to see,
        // makes the whole keyboard count.
        let catcher = UIColor(white: 0.5, alpha: 0.02)
        view.backgroundColor = catcher
        view.isOpaque = false
        keyboardView.backgroundColor = catcher
        suggestionBar.backgroundColor = catcher
        suggestionBar.delegate = self
        keyboardView.delegate = self

        for sub in [suggestionBar, keyboardView] as [UIView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        let leading = keyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        let trailing = keyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        leadingConstraint = leading
        trailingConstraint = trailing
        NSLayoutConstraint.activate([
            suggestionBar.topAnchor.constraint(equalTo: view.topAnchor),
            suggestionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            suggestionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            suggestionBar.heightAnchor.constraint(equalToConstant: barHeight),
            keyboardView.topAnchor.constraint(equalTo: suggestionBar.bottomAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -2),
            leading, trailing,
        ])
        let height = view.heightAnchor.constraint(equalToConstant: 260)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        debugLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        debugLabel.textColor = .secondaryLabel
        debugLabel.textAlignment = .center
        debugLabel.numberOfLines = 2
        debugLabel.lineBreakMode = .byTruncatingHead
        debugLabel.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        debugLabel.isUserInteractionEnabled = false
        debugLabel.isHidden = true
        debugLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(debugLabel)
        NSLayoutConstraint.activate([
            debugLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            debugLabel.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -8),
            debugLabel.bottomAnchor.constraint(equalTo: suggestionBar.bottomAnchor, constant: 1),
        ])
        keyboardView.onEvent = { [weak self] entry in self?.record(entry) }
        listener.cancelsTouchesInView = false
        listener.delaysTouchesBegan = false
        listener.delaysTouchesEnded = false
        listener.onBegan = { [weak self] touches in
            guard let self else { return }
            var mine = Set<UITouch>()
            for touch in touches {
                let p = touch.location(in: self.keyboardView)
                let target = touch.view.map { String(describing: type(of: $0)) } ?? "none"
                self.record("g:\(Int(p.x)),\(Int(p.y)) r\(Int(touch.majorRadius)) ->\(target)")
                if self.keyboardView.owns(p), !(touch.view is UIControl) { mine.insert(touch) }
            }
            if self.settings.altTouch, !mine.isEmpty { self.keyboardView.handleBegan(mine) }
        }
        listener.onMoved = { [weak self] touches in
            guard let self, self.settings.altTouch else { return }
            self.keyboardView.handleMoved(touches)
        }
        listener.onEnded = { [weak self] touches in
            guard let self, self.settings.altTouch else { return }
            self.keyboardView.handleEnded(touches)
        }
        listener.onCancelled = { [weak self] touches in
            guard let self, self.settings.altTouch else { return }
            self.keyboardView.handleCancelled(touches)
        }
        view.addGestureRecognizer(listener)
        listener.onCancelled = { [weak self] touches in
            guard let self else { return }
            self.record("g:cancelled \(touches.count)")
            if self.settings.altTouch { self.keyboardView.handleCancelled(touches) }
        }
        keyboardView.onStats = { [weak self] s in
            guard let self, !self.debugLabel.isHidden else { return }
            // "up" restarts from zero if iOS killed and relaunched the keyboard.
            let up = Int(Date().timeIntervalSince(KeyboardViewController.processStart))
            let free = os_proc_available_memory() / 1_048_576
            self.statsLine = "touch \(s.down) typed \(s.typed) cancel \(s.cancelled) miss \(s.missed) · up \(up)s · \(free)MB"
            self.renderDebug()
        }

        rebuildKeys()
        loadLexicon()

        for note in [DictationBridge.Note.stateChanged, .result, .partial] {
            DictationBridge.observe(note)
            observers.append(NotificationCenter.default.addObserver(
                forName: note.localName, object: nil, queue: .main) { [weak self] _ in
                    self?.syncDictation()
                })
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        settings = KeyboardSettings.load()
        // The strip over the suggestions is gone; the log is still recorded and
        // pasted by holding the mic.
        debugLabel.isHidden = true
        keyboardView.resolver.plain = !settings.smartTouch
        keyboardView.resolver.aim = settings.smartTouch ? aim.offsets : [:]
        keyboardView.externalTouches = settings.altTouch
        keyboardView.showPopups = settings.keyPopups
        keyboardView.allowAlternates = settings.longPressAccents
        keyboardView.allowCursor = settings.spaceCursor
        // Kept while diagnostics is on: holding it pastes the touch log.
        suggestionBar.showsMic = settings.dictation || settings.touchDebug
        if !settings.dictation {
            pollTimer?.invalidate()
            pollTimer = nil
        }
        rebuildKeys()
        syncWordFromContext()
        updateAutoShift()
        becomeActive()
        syncDictation()
    }

    private func becomeActive() {
        KeyboardViewController.active = self
        // Cross-process notifications can be missed while suspended, so also poll.
        if pollTimer == nil, settings.dictation {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.syncDictation()
            }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeActive()
        releaseEdgeTouches()
        haptic.prepare()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if view.window != nil { becomeActive() }
        releaseEdgeTouches()
    }

    /// iOS holds back touches near the screen edges until it knows they are not
    /// a system swipe, which makes the outer keys (q, a, p, l, shift) lag or
    /// miss quick taps. Ask for those touches immediately.
    /// Moves the listener up to the window, so it also sees touches that land on
    /// anything iOS has placed around or over this keyboard's own views.
    private func attachListener() {
        guard let window = view.window, listener.view !== window else { return }
        listener.view?.removeGestureRecognizer(listener)
        window.addGestureRecognizer(listener)
    }

    /// Diagnostics: every view from the keyboard up to the window, with the
    /// gesture recognizers on each, and anything stacked beside them.
    private func viewStack() -> String {
        var lines: [String] = []
        var current: UIView? = view
        while let v = current {
            let names = (v.gestureRecognizers ?? []).map { g in
                "\(type(of: g))(\(g.isEnabled ? "on" : "off")\(g.delaysTouchesBegan ? ",delays" : "")\(g.cancelsTouchesInView ? ",cancels" : ""))"
            }
            let siblings = (v.superview?.subviews ?? []).filter { $0 !== v }.map { s in
                "\(type(of: s))\(s.isHidden ? "-hidden" : "")\(s.isUserInteractionEnabled ? "" : "-noTouch")@\(Int(s.frame.minX)),\(Int(s.frame.minY)),\(Int(s.frame.width))x\(Int(s.frame.height))"
            }
            lines.append("\(type(of: v)) \(Int(v.frame.width))x\(Int(v.frame.height)) multi=\(v.isMultipleTouchEnabled) gr=[\(names.joined(separator: " "))] beside=[\(siblings.joined(separator: " "))]")
            current = v.superview
        }
        let windows = (view.window?.windowScene?.windows ?? []).map { "\(type(of: $0))" }
        lines.append("windows=[\(windows.joined(separator: " "))]")
        return lines.joined(separator: "\n")
    }

    private func releaseEdgeTouches() {
        attachListener()
        // Every view between the keys and the window must accept a second finger
        // while the first is still down.
        var current: UIView? = view
        while let v = current {
            v.isMultipleTouchEnabled = true
            v.isExclusiveTouch = false
            current = v.superview
        }
        guard settings.edgeTouchFix else { return }
        // Apple's own gesture handlers, on the window and on every view above this
        // keyboard, must not hold back or take away key presses.
        current = view
        while let v = current {
            for g in v.gestureRecognizers ?? [] where g !== listener {
                g.delaysTouchesBegan = false
                g.cancelsTouchesInView = false
            }
            current = v.superview
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
        if awaitingResult {
            KeyboardViewController.live.hidden = true
            KeyboardViewController.saveLive()
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        applyMetrics()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        becomeActive()
        // iOS also reports our own keystrokes here, a moment late. Re-reading the
        // text then can see a stale copy and lose track of the word being typed.
        guard Date().timeIntervalSince(lastOwnEdit) > 0.4 else { return }
        record("  textDidChange")
        syncWordFromContext()
        updateAutoShift()
        keyboardView.returnTitle = returnTitle
    }

    // MARK: Layout

    private var rowCount: Int {
        4 + ((settings.numberRow && page == .letters) ? 1 : 0)
    }

    private func applyMetrics() {
        let landscape = traitCollection.verticalSizeClass == .compact
        let rowHeight: CGFloat = landscape ? 36 : settings.keyHeight.points
        let target = barHeight + rowHeight * CGFloat(rowCount) + 2
        if heightConstraint?.constant != target { heightConstraint?.constant = target }
        let inset = landscape ? 0 : sideInset
        let lead: CGFloat = settings.handedness == .right ? inset : 0
        let trail: CGFloat = settings.handedness == .left ? -inset : 0
        if leadingConstraint?.constant != lead { leadingConstraint?.constant = lead }
        if trailingConstraint?.constant != trail { trailingConstraint?.constant = trail }
    }

    private func rebuildKeys() {
        let rows = LayoutEngine.rows(layout: settings.layout, page: page, numberRow: settings.numberRow,
                                     showGlobe: needsInputModeSwitchKey, showMic: false)
        keyboardView.setRows(rows)
        keyboardView.shiftState = shift
        keyboardView.returnTitle = returnTitle
        applyMetrics()
    }

    private var returnTitle: String {
        switch textDocumentProxy.returnKeyType ?? .default {
        case .go: return "go"
        case .search, .google, .yahoo: return "search"
        case .send: return "send"
        case .done: return "done"
        case .next: return "next"
        case .join: return "join"
        default: return "return"
        }
    }

    private func loadLexicon() {
        workQueue.async { [weak self] in
            guard let url = Bundle.main.url(forResource: "words", withExtension: "txt"),
                  let lexicon = Lexicon(contentsOf: url) else { return }
            let corrector = Autocorrector(lexicon: lexicon)
            if let pairs = Bundle.main.url(forResource: "bigrams", withExtension: "bin"),
               let data = try? Data(contentsOf: pairs, options: .alwaysMapped) {
                corrector.bigrams = BigramModel(data: data, wordCount: lexicon.words.count)
            }
            DispatchQueue.main.async {
                self?.lexicon = lexicon
                self?.corrector = corrector
                self?.refreshSuggestions()
            }
        }
    }

    // MARK: Typing

    private var autocorrectAllowed: Bool {
        guard settings.autocorrect, !suppressAutocorrect else { return false }
        if textDocumentProxy.autocorrectionType == .no { return false }
        if textDocumentProxy.isSecureTextEntry == true { return false }
        if let type = textDocumentProxy.textContentType ?? nil,
           [.password, .newPassword, .username, .oneTimeCode, .emailAddress, .URL].contains(type) {
            return false
        }
        switch textDocumentProxy.keyboardType ?? .default {
        case .URL, .emailAddress, .webSearch, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    private func typeCharacter(_ s: String, at point: CGPoint?) {
        lastAutocorrect = nil
        let isLetter = s.first?.isLetter == true
        checkSync()
        if isLetter || (s == "'" && !currentWord.isEmpty) {
            let out = (isLetter && shift != .off) ? s.uppercased() : s
            textDocumentProxy.insertText(out)
            log(out)
            currentWord += out
            currentTouches.append(point)
            if shift == .on { shift = .off }
        } else {
            let afterWord = currentWord.count >= 2
            // Letters run straight into a digit or symbol ("pass1", "user_name")
            // are a code or a password, not a word to correct.
            if s.count == 1, ".,!?;:)]}\"'\u{201D}\u{2019}\u{2026}-\u{2014}".contains(s) {
                commitWord()
            } else {
                resetWord()
            }
            textDocumentProxy.insertText(s)
            log(s)
            dotJoin = s == "." && afterWord
        }
        afterEdit()
    }

    private func typeSpace() {
        checkSync()
        let before = settings.doubleSpacePeriod ? (textDocumentProxy.documentContextBeforeInput ?? "") : ""
        let quick = Date().timeIntervalSince(lastSpace) < 1.0
        if settings.doubleSpacePeriod, currentWord.isEmpty, quick, before.hasSuffix(" "), !before.hasSuffix("  "),
           let previous = before.dropLast().last, previous.isLetter || previous.isNumber || ")\"'".contains(previous) {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            log("[_>.]")
            lastAutocorrect = nil
            lastSpace = .distantPast
        } else {
            lastAutocorrect = nil
            commitWord()
            textDocumentProxy.insertText(" ")
            log("_")
            lastSpace = Date()
        }
        if page != .letters {
            page = .letters
            rebuildKeys()
        }
        afterEdit()
    }

    private func backspace() {
        if let last = lastAutocorrect {
            lastAutocorrect = nil
            let before = textDocumentProxy.documentContextBeforeInput ?? ""
            if before.hasSuffix(last.replacement + " "), !last.replacement.contains(" ") {
                // Only the space goes. The corrected word stays and can be carried on
                // ("could" + "n't").
                textDocumentProxy.deleteBackward()
                record("  ins < (kept \(last.replacement))")
                currentWord = last.replacement
                currentTouches = Array(repeating: nil, count: last.replacement.count)
                afterEdit()
                return
            }
        }
        textDocumentProxy.deleteBackward()
        log("<")
        if !currentWord.isEmpty {
            currentWord.removeLast()
            currentTouches.removeLast()
            // Deleted the whole word: whatever is typed next is a new word.
            if currentWord.isEmpty { suppressAutocorrect = false }
        } else {
            syncWordFromContext()
        }
        afterEdit()
    }

    private func deleteWord() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard !before.isEmpty else { return }
        var count = 0
        var seenWord = false
        for ch in before.reversed() {
            if ch.isWhitespace || ch.isPunctuation {
                if seenWord { break }
            } else {
                seenWord = true
            }
            count += 1
        }
        for _ in 0..<max(1, count) { textDocumentProxy.deleteBackward() }
        record("  delete-word \(max(1, count))")
        resetWord()
        afterEdit()
    }

    /// Ends the current word, applying the autocorrection if there is one.
    private func commitWord() {
        defer { resetWord() }
        guard !currentWord.isEmpty, autocorrectAllowed else { return }
        // Same for letters that follow a digit or symbol with no space ("4ever").
        let context = textDocumentProxy.documentContextBeforeInput ?? ""
        if !dotJoin, context.hasSuffix(currentWord), let lead = context.dropLast(currentWord.count).last,
           !lead.isWhitespace, !"([{\"'\u{201C}\u{2018}-\u{2014}".contains(lead) {
            return
        }
        var evaluated = pendingWord == currentWord ? pending : nil
        if evaluated == nil {
            let before = previousWords()
            evaluated = corrector?.evaluate(typed: currentWord, touches: currentTouches, geometry: aimedGeometry,
                                            previous: before.previous, twoBack: before.twoBack)
        }
        guard let result = evaluated else { return }
        let target = autocorrectTarget(result, for: currentWord, committing: true)
        // "the.quick": the "." was meant as a space.
        if dotJoin, periodWasSpace(before: currentWord, known: target != nil || result.typedIsKnown) {
            for _ in 0...currentWord.count { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(" " + currentWord)
            log("[.>_]")
        }
        // Typed again exactly as before, right after being corrected: it was
        // meant. Leave it alone, now and from here on.
        if target != nil, let recent = recentFix, recent.typed == currentWord.lowercased(),
           Date().timeIntervalSince(recent.date) < 120 {
            learn(currentWord)
            record("  kept \(currentWord) (retyped)")
            recentFix = nil
            return
        }
        if target != nil || result.typedIsKnown { learnAim(typed: currentWord, meant: target ?? currentWord) }
        guard let fix = target else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(currentWord) else { return }
        for _ in 0..<currentWord.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(fix)
        log("[\(currentWord)>\(fix)]")
        lastAutocorrect = (currentWord, fix)
        recentFix = (currentWord.lowercased(), Date())
    }

    private func autocorrectTarget(_ result: CorrectionResult, for word: String, committing: Bool = false) -> String? {
        guard autocorrectAllowed else { return nil }
        let lower = word.lowercased()
        if learnedWords.contains(lower) { return nil }
        if let fix = result.autocorrect, fix != word {
            // Our dictionary has the word and the touches still point elsewhere.
            if result.typedIsKnown { return fix }
            // Changing only case or adding an apostrophe ("im" -> "I'm") is always safe;
            // otherwise leave alone words the system dictionary knows (names, slang).
            let plain = fix.lowercased().replacingOccurrences(of: "'", with: "")
            // ...unless the touches themselves say the other word was meant ("kelt"
            // with the L tapped on the edge of P is "kept").
            if plain != lower, word.count > 2, !result.confident, settings.systemSpellCheck, systemKnows(word) { return nil }
            return fix
        }
        // Second opinion from the system spell checker for what our engine let
        // through. Only when the word is finished: it is too slow for every key.
        guard committing, word.count >= 3, settings.systemSpellCheck else { return nil }
        if result.typedIsKnown {
            // Only from what the background check already found. Asking the system
            // checker here, for every word typed, froze the keyboard at each space.
            return systemKnownCache[word] == false ? result.alternative : nil
        }
        guard !systemKnows(word) else { return nil }
        return word.count >= 4 ? systemGuess(word) : nil
    }

    /// The system spell checker's best guess, for typos too mangled for our engine.
    private func systemGuess(_ word: String) -> String? {
        let range = NSRange(location: 0, length: word.utf16.count)
        guard let guess = textChecker.guesses(forWordRange: range, in: word, language: "en_US")?.first,
              guess != word, !guess.isEmpty,
              guess.allSatisfy({ $0.isLetter || $0 == "'" || $0 == " " }) else { return nil }
        return guess
    }

    /// The two words before the one being typed. `Autocorrector.sentenceStart`
    /// marks the start of a sentence; nil means unknown (after a comma, a number...).
    private func previousWords() -> (previous: String?, twoBack: String?) {
        var before = Substring(textDocumentProxy.documentContextBeforeInput ?? "")
        if !currentWord.isEmpty, before.hasSuffix(currentWord) { before = before.dropLast(currentWord.count) }
        var found: [String?] = []
        for _ in 0..<2 {
            if before.isEmpty { found.append(Autocorrector.sentenceStart); break }
            guard before.last == " " || before.last == "\n" else { found.append(nil); break }
            let newline = before.last == "\n"
            while let last = before.last, last == " " || last == "\n" { before = before.dropLast() }
            guard let end = before.last, !newline, !".!?".contains(end) else {
                found.append(Autocorrector.sentenceStart)
                break
            }
            var word = ""
            while let last = before.last, last.isLetter || last == "'" || last == "\u{2019}" {
                word.insert(last == "\u{2019}" ? "'" : last, at: word.startIndex)
                before = before.dropLast()
            }
            guard !word.isEmpty else { found.append(nil); break }
            found.append(word)
            // The loop continues only across a single plain space.
            guard before.last == " " || before.isEmpty else { break }
        }
        return (found.first ?? nil, found.count > 1 ? found[1] : nil)
    }

    private func systemKnows(_ word: String) -> Bool {
        if let cached = systemKnownCache[word] { return cached }
        let range = NSRange(location: 0, length: word.utf16.count)
        let missed = textChecker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0,
                                                       wrap: false, language: "en_US")
        let known = missed.location == NSNotFound
        if systemKnownCache.count > 200 { systemKnownCache.removeAll() }
        systemKnownCache[word] = known
        return known
    }

    private func learn(_ word: String) {
        learnedWords.insert(word.lowercased())
        UserDefaults.standard.set(Array(learnedWords), forKey: "learnedWords2")
    }

    /// A dictionary word used often enough that it is probably finished.
    private func isCommonWord(_ word: String) -> Bool {
        guard word.count >= 2 || word.lowercased() == "a" || word == "I", let lexicon,
              let i = lexicon.index(of: word.lowercased()) else { return false }
        return lexicon.counts[i] / lexicon.total >= 1e-5
    }

    /// "word.word" typed with no space, where the "." was a space-bar miss.
    private func periodWasSpace(before word: String, known: Bool) -> Bool {
        guard known, word.count >= 2, !KeyboardViewController.dotSuffixes.contains(word.lowercased()) else { return false }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix("." + word),
              let token = before.split(whereSeparator: { $0 == " " || $0 == "\n" }).last else { return false }
        // One dot between two runs of letters: not an address, a path or "e.g.".
        return token.filter({ $0 == "." }).count == 1 && token.allSatisfy { $0.isLetter || $0 == "." || $0 == "'" }
    }

    private static let dotSuffixes: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "co", "uk", "us", "ai", "app", "dev", "me", "tv", "info", "biz",
        "html", "htm", "php", "js", "ts", "css", "py", "md", "txt", "pdf", "doc", "docx", "xls", "xlsx", "jpg",
        "jpeg", "png", "gif", "zip", "exe", "json", "xml", "csv", "swift", "log", "mp3", "mp4",
    ]

    private func resetWord() {
        dotJoin = false
        currentWord = ""
        currentTouches = []
        suppressAutocorrect = false
        pending = nil
        pendingWord = ""
    }

    /// Picks up the word under the cursor when the text changed behind our back.
    private func syncWordFromContext() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        var trailing = String(before.reversed().prefix { $0.isLetter || $0 == "'" }.reversed())
        while trailing.hasPrefix("'") { trailing.removeFirst() }
        guard trailing != currentWord else { return }
        resetWord()
        currentWord = trailing
        currentTouches = Array(repeating: nil, count: trailing.count)
        lastAutocorrect = nil
        refreshSuggestions()
    }

    private func afterEdit() {
        lastOwnEdit = Date()
        updateAutoShift()
        refreshSuggestions()
    }

    private func updateAutoShift() {
        defer { keyboardView.shiftState = shift }
        guard shift != .locked, page == .letters, settings.autoCapitalize else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let should: Bool
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .none:
            should = false
        case .allCharacters:
            should = true
        case .words:
            should = before.isEmpty || before.last?.isWhitespace == true
        default:
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            if before.isEmpty || trimmed.isEmpty || before.last?.isNewline == true {
                should = true
            } else if before.last == " ", let end = trimmed.last {
                should = ".!?".contains(end)
            } else {
                should = false
            }
        }
        shift = should ? .on : .off
    }

    private func toggleShift() {
        let now = Date()
        switch shift {
        case .off: shift = .on
        case .on: shift = now.timeIntervalSince(lastShiftTap) < 0.35 ? .locked : .off
        case .locked: shift = .off
        }
        lastShiftTap = now
        keyboardView.shiftState = shift
    }

    // MARK: Suggestions

    private func refreshSuggestions() {
        generation += 1
        let gen = generation
        newestRequest.value = gen
        let word = currentWord
        if settings.smartTouch, page == .letters {
            keyboardView.letterPriors = lexicon?.nextLetterPriors(prefix: word) ?? [:]
            keyboardView.wordComplete = autocorrectAllowed && isCommonWord(word)
        } else {
            keyboardView.letterPriors = [:]
            keyboardView.wordComplete = false
        }
        keyboardView.midWord = !word.isEmpty
        guard settings.suggestions || settings.autocorrect else {
            // Nothing to work out: no reading the text field, no background work.
            pending = nil
            pendingWord = ""
            predictions = []
            suggestionBar.items = []
            return
        }
        let before = previousWords()
        guard let corrector, !word.isEmpty else {
            pending = nil
            pendingWord = ""
            // Nothing typed yet: offer the words that usually come next.
            predictions = (settings.autocorrect ? corrector?.predictions(after: before.previous, twoBack: before.twoBack) : nil) ?? []
            renderBar()
            return
        }
        let touches = currentTouches
        let geo = self.aimedGeometry
        let newest = newestRequest
        let checker = backgroundChecker
        let useSystem = settings.systemSpellCheck
        workQueue.async { [weak self] in
            // Typing has moved on: skip this one.
            guard newest.value == gen else { return }
            let result = corrector.evaluate(typed: word, touches: touches, geometry: geo,
                                            previous: before.previous, twoBack: before.twoBack)
            // Ask the system spell checker here, off the main thread.
            var known: Bool?
            if useSystem, word.count >= 3, result.typedIsKnown ? result.alternative != nil : true {
                let range = NSRange(location: 0, length: word.utf16.count)
                known = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0,
                                                      wrap: false, language: "en_US").location == NSNotFound
            }
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                if let known {
                    if self.systemKnownCache.count > 200 { self.systemKnownCache.removeAll() }
                    self.systemKnownCache[word] = known
                }
                self.pending = result
                self.pendingWord = word
                self.renderBar()
            }
        }
    }

    private func renderBar() {
        guard settings.suggestions else {
            suggestionBar.items = []
            return
        }
        guard let result = pending, pendingWord == currentWord, !currentWord.isEmpty else {
            // Shown the way they will be typed: "I", and capitalised at a sentence start.
            let capital = shift != .off
            suggestionBar.items = currentWord.isEmpty ? predictions.map {
                let word = $0 == "i" || $0.hasPrefix("i'") ? "I" + $0.dropFirst() : $0
                return SuggestionBar.Item(text: capital ? word.prefix(1).uppercased() + word.dropFirst() : word)
            } : []
            return
        }
        var items: [SuggestionBar.Item] = []
        if let fix = autocorrectTarget(result, for: currentWord) {
            items.append(.init(text: currentWord, kind: .literal))
            items.append(.init(text: fix, kind: .primary))
            if let next = result.suggestions.first(where: { $0 != fix }) {
                items.append(.init(text: next))
            }
        } else {
            items = result.suggestions.prefix(3).map { SuggestionBar.Item(text: $0) }
        }
        suggestionBar.items = items
    }

    // MARK: Dictation

    private func micTapped() {
        // Two separate causes, so the message says which one it is.
        guard hasFullAccess else {
            flash("Turn on Allow Full Access: Settings › Keyboards › Lazy Keyboard")
            return
        }
        guard AppGroup.containerURL != nil else {
            flash("Keyboard can't reach the app's shared storage (\(AppGroup.identifier))")
            return
        }
        if dictMode == .listening {
            stopDictation()
            return
        }
        if dictMode == .transcribing { return }
        becomeActive()
        commitWord()
        dictationDismissed = false
        KeyboardViewController.live.asked = Date()
        KeyboardViewController.saveLive()
        if DictationBridge.status.sessionAlive {
            dictMode = .starting
            DictationBridge.post(.start)
            startTimeout?.invalidate()
            startTimeout = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self, self.dictMode == .starting else { return }
                self.launchApp()
            }
        } else {
            launchApp()
        }
    }

    /// The microphone lives in the app; opening it starts recording, then the
    /// user swipes back and finishes from the keyboard.
    /// A value iOS keeps on the keyboard's hidden parent. Checked to exist
    /// first: asking for a missing one would crash the keyboard.
    private func hostValue(_ key: String) -> Any? {
        guard let parent,
              parent.responds(to: NSSelectorFromString(key)) || class_getInstanceVariable(type(of: parent), key) != nil
        else { return nil }
        return parent.value(forKey: key)
    }

    private func launchApp() {
        dictMode = .hidden
        // Tell the app where to send the user back to, as far as iOS lets on.
        let bundle = hostValue("_hostBundleID") as? String
        let pid = (hostValue("_hostProcessIdentifier") as? NSNumber)?.intValue
        SharedStore.write(HostInfo(bundle: bundle, pid: pid, date: Date()), to: HostInfo.file)
        record("  host \(bundle ?? "unknown") pid \(pid.map(String.init) ?? "unknown")")
        guard let url = URL(string: "lazykeyboard://dictate") else { return }
        if !openContainerApp(url) {
            flash("Open the Lazy Keyboard app once to start dictation")
        }
    }

    private func stopDictation() {
        dictMode = .transcribing
        DictationBridge.post(.stop)
    }

    private func cancelDictation() {
        startTimeout?.invalidate()
        // Take back what was typed live.
        if !liveInserted.isEmpty { replaceLive(with: nil) }
        endLive()
        // Always tell the app, whatever it is doing: recording, transcribing or
        // showing an error.
        DictationBridge.post(.cancel)
        KeyboardViewController.live.recording = nil
        KeyboardViewController.live.asked = nil
        awaitingResult = false
        dictationDismissed = true
        dictMode = .hidden
    }

    private func syncDictation() {
        guard settings.dictation, hasFullAccess, KeyboardViewController.active === self, view.window != nil else { return }
        let status = DictationBridge.status
        if dictationDismissed {
            if status.sessionAlive, status.state != .idle {
                // The app has not caught up yet: ask again and stay closed.
                DictationBridge.post(.cancel)
                dictMode = .hidden
                return
            }
            dictationDismissed = false
            _ = DictationBridge.takeResult()
            dictMode = .hidden
            return
        }
        if status.sessionAlive {
            switch status.state {
            case .recording:
                startTimeout?.invalidate()
                dictMode = .listening
                // Not this keyboard's recording: the stop button shows, so it can
                // be ended, but none of it is typed.
                guard claimRecording(status) else { return }
                trackDocument()
                if KeyboardViewController.live.moved {
                    // The recording belongs to the chat it was started in.
                    record("  dict ended: keyboard is in another text box")
                    cancelDictation()
                    return
                }
                if KeyboardViewController.live.hidden {
                    KeyboardViewController.live.hidden = false
                    // Back after being off screen, and the words typed so far are
                    // gone: the message was sent or this is another chat.
                    if !liveInserted.isEmpty, !liveTextIntact() {
                        record("  dict ended: live text gone after the keyboard came back")
                        liveInserted = ""
                        cancelDictation()
                        return
                    }
                }
                let partial = DictationBridge.partial
                if let partial, !partial.text.isEmpty, partial.session != finishedSession {
                    if liveSession != partial.session {
                        if liveSession != nil { record("  dict new session while live") }
                        endLive()
                        liveSession = partial.session
                    }
                    replaceLive(with: partial.text)
                }
                if settings.touchDebug {
                    let kb = liveBroken ? "kb stopped: text changed"
                        : "kb \(partial?.text.count ?? 0) seen, \(liveInserted.count) typed"
                    dictNote = (status.live ?? "live: no report from app") + " · " + kb
                } else {
                    dictNote = nil
                }
                return
            case .transcribing:
                dictMode = .transcribing
                if claimRecording(status) {
                    trackDocument()
                    if KeyboardViewController.live.moved { cancelDictation() }
                }
                return
            case .error:
                dictMode = .failed(status.error ?? "Dictation failed")
                return
            case .idle:
                break
            }
        }
        if dictMode != .starting { dictMode = .hidden }
        // Only a recording this keyboard owns gets pasted. Anything else is used
        // up and dropped rather than turning up somewhere it was not spoken.
        let expected = awaitingResult
        if expected { trackDocument() }
        let moved = expected && KeyboardViewController.live.moved
        if dictMode != .starting { awaitingResult = false }
        if let text = DictationBridge.takeResult(maxAge: expected ? 120 : 0), !text.isEmpty {
            dictMode = .hidden
            awaitingResult = false
            if moved, liveInserted.isEmpty {
                // Dictated in another chat or field: not pasted here.
                record("  dict final dropped (other text box)")
            } else if liveInserted.isEmpty, liveSkipWords == 0 {
                record("  dict final pasted whole (\(text.count) chars, no live text)")
                insertDictation(text)
            } else {
                // Swap the live text for the final pass; anything the user edited stays.
                replaceLive(with: text, final: true)
                afterEdit()
            }
            endLive()
        }
    }

    private func endLive() {
        if let session = liveSession { finishedSession = session }
        liveSkipWords = 0
        liveSeenWords = 0
        liveSession = nil
        liveInserted = ""
        liveLead = ""
        liveBroken = false
    }

    /// Makes the text field show `text` for the current recording, changing only
    /// what differs from what is already there. nil removes it.
    private func replaceLive(with text: String?, final: Bool = false) {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        // The live text is gone and the box is empty: the message was sent (or
        // cleared) with the recording still running. That ends the recording;
        // nothing more is typed from it, here or in the next chat. Seen twice
        // before acting, in case an app reports an empty box for a moment.
        if !liveInserted.isEmpty, before.isEmpty, text != nil, !final {
            KeyboardViewController.live.emptyChecks += 1
            guard KeyboardViewController.live.emptyChecks >= 2 else { return }
            KeyboardViewController.live.emptyChecks = 0
            record("  dict ended: text box emptied while recording")
            liveInserted = ""
            cancelDictation()
            return
        }
        KeyboardViewController.live.emptyChecks = 0
        if !liveInserted.isEmpty {
            // Apps only show keyboards the last stretch of text, so compare what we can see.
            // An empty field means the text was sent or cleared.
            // Apps restyle quotes and apostrophes as they go in; that is not an edit.
            let shown = KeyboardViewController.plainQuotes(before)
            let typed = KeyboardViewController.plainQuotes(liveInserted)
            let intact = !shown.isEmpty && (shown.count >= typed.count
                ? shown.hasSuffix(typed) : typed.hasSuffix(shown))
            if !intact {
                record("  dict changed\(final ? " at end" : ""): field …\(shown.suffix(24))| ours …\(typed.suffix(24))|")
                // The user edited or moved the cursor. What is there is theirs now;
                // only speech from here on is added, wherever the cursor is.
                liveSkipWords = liveSeenWords
                liveInserted = ""
                // Changed after the last words were heard (sent, cleared, another
                // field): the final pass has nothing to add, so nothing is pasted.
                if text == nil || final { return }
            }
        }
        // After an edit the final pass cannot be lined up with what is there by
        // counting words, so what was typed live stays as it is.
        if final, liveSkipWords > 0 {
            record("  dict final kept live text (edited at word \(liveSkipWords))")
            return
        }
        if final { record("  dict final replaces \(liveInserted.count) chars") }
        var wanted = text
        if let spoken = text {
            if liveSkipWords > 0 { wanted = KeyboardViewController.dropWords(spoken, liveSkipWords) }
            liveSeenWords = KeyboardViewController.wordCount(spoken)
        }
        if liveInserted.isEmpty {
            guard let first = wanted, !first.isEmpty else { return }
            commitWord()
            liveLead = ""
            let now = textDocumentProxy.documentContextBeforeInput ?? ""
            if let last = now.last, !last.isWhitespace, !"([{\"\u{201C}".contains(last) { liveLead = " " }
        }
        var target = ""
        if let wanted, !wanted.isEmpty { target = liveLead + wanted }
        guard target != liveInserted else { return }
        let old = Array(liveInserted)
        let new = Array(target)
        var common = 0
        while common < old.count, common < new.count, old[common] == new[common] { common += 1 }
        for _ in 0..<(old.count - common) { textDocumentProxy.deleteBackward() }
        if common < new.count { textDocumentProxy.insertText(String(new[common...])) }
        liveInserted = target
        lastOwnEdit = Date()
        resetWord()
    }

    private static func plainQuotes(_ text: String) -> String {
        String(text.map { c -> Character in
            switch c {
            case "\u{2018}", "\u{2019}": return "'"
            case "\u{201C}", "\u{201D}": return "\""
            default: return c
            }
        })
    }

    private static func wordCount(_ text: String) -> Int {
        text.split(separator: " ", omittingEmptySubsequences: true).count
    }

    private static func dropWords(_ text: String, _ count: Int) -> String {
        text.split(separator: " ", omittingEmptySubsequences: true).dropFirst(count).joined(separator: " ")
    }

    private func insertDictation(_ text: String) {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        var out = text
        if let last = before.last, !last.isWhitespace, !"([{\"“".contains(last) { out = " " + out }
        textDocumentProxy.insertText(out)
        resetWord()
        afterEdit()
    }

    private func flash(_ message: String) {
        suggestionBar.message = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.suggestionBar.message == message { self?.suggestionBar.message = nil }
        }
    }

    /// Extensions have no public API for opening their own app, so walk up to
    /// the host's UIApplication and call open(_:options:completionHandler:).
    private func openContainerApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        guard let appClass = NSClassFromString("UIApplication") else { return false }
        var responder: UIResponder? = self
        while let current = responder {
            if current.isKind(of: appClass), current.responds(to: selector),
               let imp = current.method(for: selector) {
                typealias Open = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                unsafeBitCast(imp, to: Open.self)(current, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }
}

// MARK: - KeyboardViewDelegate

extension KeyboardViewController: KeyboardViewDelegate {
    func keyboardView(_ view: KeyboardView, didCommit key: Key, at point: CGPoint?) {
        switch key.kind {
        case .character(let s):
            click(1104)
            typeCharacter(s, at: point)
        case .space:
            click(1104)
            typeSpace()
        case .backspace:
            click(1155)
            backspace()
        case .returnKey:
            click(1156)
            lastAutocorrect = nil
            commitWord()
            textDocumentProxy.insertText("\n")
            afterEdit()
        case .shift:
            click(1156)
            toggleShift()
        case .page(let next):
            click(1156)
            page = next
            rebuildKeys()
            refreshSuggestions()
        case .globe:
            advanceToNextInputMode()
        case .mic:
            micTapped()
        }
    }

    func keyboardView(_ view: KeyboardView, moveCursorBy offset: Int) {
        if !currentWord.isEmpty || lastAutocorrect != nil {
            resetWord()
            lastAutocorrect = nil
            suggestionBar.items = []
        }
        record("  cursor \(offset)")
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        if settings.haptics, hasFullAccess { haptic.impactOccurred(intensity: 0.5) }
    }

    func keyboardViewDeleteWord(_ view: KeyboardView) {
        deleteWord()
    }

    func keyboardViewDidTouchDown(_ view: KeyboardView) {
        becomeActive()
        if settings.haptics, hasFullAccess { haptic.impactOccurred() }
    }

    func keyboardViewDidLayout(_ view: KeyboardView) {
        if page == .letters, let g = KeyGeometry(frames: view.frames) { geometry = g }
    }
}

// MARK: - SuggestionBarDelegate

extension KeyboardViewController: SuggestionBarDelegate {
    func suggestionBarDidHoldMic(_ bar: SuggestionBar) {
        // While recording, a hold throws the recording away.
        if dictMode == .listening {
            if settings.haptics, hasFullAccess { haptic.impactOccurred(intensity: 1) }
            cancelDictation()
            flash("Dictation cancelled")
            return
        }
        // Diagnostics only: paste the recorded touch log into the text field.
        guard settings.touchDebug else { return }
        if settings.haptics, hasFullAccess { haptic.impactOccurred(intensity: 1) }
        pasteReport()
    }

    func suggestionBarDidTapMic(_ bar: SuggestionBar) {
        guard settings.dictation else {
            flash("Dictation is switched off in the Lazy Keyboard app")
            return
        }
        if settings.haptics, hasFullAccess { haptic.impactOccurred() }
        micTapped()
    }

    func suggestionBar(_ bar: SuggestionBar, didSelect item: SuggestionBar.Item) {
        record("  SUGGESTION-TAPPED \"\(item.text)\" over \"\(currentWord)\"")
        guard !currentWord.isEmpty else {
            // A next-word prediction: nothing to replace, just type it.
            guard !item.text.isEmpty else { return }
            textDocumentProxy.insertText(item.text + " ")
            lastAutocorrect = nil
            resetWord()
            afterEdit()
            return
        }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        switch item.kind {
        case .literal:
            learn(currentWord)
            textDocumentProxy.insertText(" ")
        case .normal, .primary:
            guard before.hasSuffix(currentWord) else { return }
            for _ in 0..<currentWord.count { textDocumentProxy.deleteBackward() }
            textDocumentProxy.insertText(item.text + " ")
        }
        lastAutocorrect = nil
        resetWord()
        afterEdit()
    }
}

/// A number that can be read from any thread.
final class RequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
