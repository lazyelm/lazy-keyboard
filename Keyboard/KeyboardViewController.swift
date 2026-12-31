import UIKit

final class KeyboardViewController: UIInputViewController {
    private var settings = KeyboardSettings.load()
    private let suggestionBar = SuggestionBar()
    private let keyboardView = KeyboardView()
    private let overlay = DictationOverlay()
    private var heightConstraint: NSLayoutConstraint?
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?

    private var lexicon: Lexicon?
    private var corrector: Autocorrector?
    private var geometry: KeyGeometry?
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
    private var systemKnownCache: [String: Bool] = [:]
    private var learnedWords = Set(UserDefaults.standard.stringArray(forKey: "learnedWords") ?? [])

    // Dictation state
    private var startTimeout: Timer?
    private var pollTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    private let barHeight: CGFloat = 42
    private let sideInset: CGFloat = 58

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        suggestionBar.delegate = self
        keyboardView.delegate = self
        overlay.onStop = { [weak self] in self?.stopDictation() }
        overlay.onCancel = { [weak self] in self?.cancelDictation() }

        for sub in [suggestionBar, keyboardView, overlay] as [UIView] {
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
            overlay.topAnchor.constraint(equalTo: view.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        let height = view.heightAnchor.constraint(equalToConstant: 260)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        rebuildKeys()
        loadLexicon()

        for note in [DictationBridge.Note.stateChanged, .result] {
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
        rebuildKeys()
        syncWordFromContext()
        updateAutoShift()
        syncDictation()
        // Cross-process notifications can be missed while suspended, so also poll.
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.syncDictation()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        applyMetrics()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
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
                                     showGlobe: needsInputModeSwitchKey, showMic: true)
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
        if isLetter || (s == "'" && !currentWord.isEmpty) {
            let out = (isLetter && shift != .off) ? s.uppercased() : s
            textDocumentProxy.insertText(out)
            currentWord += out
            currentTouches.append(point)
            if shift == .on { shift = .off }
        } else {
            commitWord()
            textDocumentProxy.insertText(s)
        }
        afterEdit()
    }

    private func typeSpace() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let quick = Date().timeIntervalSince(lastSpace) < 1.0
        if settings.doubleSpacePeriod, currentWord.isEmpty, quick, before.hasSuffix(" "), !before.hasSuffix("  "),
           let previous = before.dropLast().last, previous.isLetter || previous.isNumber || ")\"'".contains(previous) {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
            lastAutocorrect = nil
            lastSpace = .distantPast
        } else {
            lastAutocorrect = nil
            commitWord()
            textDocumentProxy.insertText(" ")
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
            if before.hasSuffix(last.replacement + " ") {
                // Undo the correction and remember the word as intentional.
                for _ in 0..<(last.replacement.count + 1) { textDocumentProxy.deleteBackward() }
                textDocumentProxy.insertText(last.original)
                currentWord = last.original
                currentTouches = Array(repeating: nil, count: last.original.count)
                suppressAutocorrect = true
                learn(last.original)
                afterEdit()
                return
            }
        }
        textDocumentProxy.deleteBackward()
        if !currentWord.isEmpty {
            currentWord.removeLast()
            currentTouches.removeLast()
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
        resetWord()
        afterEdit()
    }

    /// Ends the current word, applying the autocorrection if there is one.
    private func commitWord() {
        defer { resetWord() }
        guard !currentWord.isEmpty, autocorrectAllowed else { return }
        var evaluated = pendingWord == currentWord ? pending : nil
        if evaluated == nil {
            evaluated = corrector?.evaluate(typed: currentWord, touches: currentTouches, geometry: geometry)
        }
        guard let result = evaluated, let fix = autocorrectTarget(result, for: currentWord) else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        guard before.hasSuffix(currentWord) else { return }
        for _ in 0..<currentWord.count { textDocumentProxy.deleteBackward() }
        textDocumentProxy.insertText(fix)
        lastAutocorrect = (currentWord, fix)
    }

    private func autocorrectTarget(_ result: CorrectionResult, for word: String) -> String? {
        guard autocorrectAllowed, let fix = result.autocorrect, fix != word else { return nil }
        let lower = word.lowercased()
        if learnedWords.contains(lower) { return nil }
        // Changing only case or adding an apostrophe ("im" -> "I'm") is always safe;
        // otherwise leave alone words the system dictionary knows (names, slang).
        let plain = fix.lowercased().replacingOccurrences(of: "'", with: "")
        if plain != lower, word.count > 2, systemKnows(word) { return nil }
        return fix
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
        UserDefaults.standard.set(Array(learnedWords), forKey: "learnedWords")
    }

    private func resetWord() {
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
        let word = currentWord
        if settings.smartTouch, page == .letters {
            keyboardView.letterPriors = lexicon?.nextLetterPriors(prefix: word) ?? [:]
        } else {
            keyboardView.letterPriors = [:]
        }
        guard let corrector, !word.isEmpty else {
            pending = nil
            pendingWord = ""
            renderBar()
            return
        }
        let touches = currentTouches
        let geo = self.geometry
        workQueue.async { [weak self] in
            let result = corrector.evaluate(typed: word, touches: touches, geometry: geo)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.pending = result
                self.pendingWord = word
                self.renderBar()
            }
        }
    }

    private func renderBar() {
        guard let result = pending, pendingWord == currentWord, !currentWord.isEmpty else {
            suggestionBar.items = []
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
        commitWord()
        if DictationBridge.status.sessionAlive {
            overlay.mode = .starting
            DictationBridge.post(.start)
            startTimeout?.invalidate()
            startTimeout = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self, self.overlay.mode == .starting else { return }
                self.launchApp()
            }
        } else {
            launchApp()
        }
    }

    /// The microphone lives in the app; opening it starts recording, then the
    /// user swipes back and finishes from the keyboard.
    private func launchApp() {
        overlay.mode = .hidden
        guard let url = URL(string: "lazykeyboard://dictate") else { return }
        if !openContainerApp(url) {
            flash("Open the Lazy Keyboard app once to start dictation")
        }
    }

    private func stopDictation() {
        overlay.mode = .transcribing
        DictationBridge.post(.stop)
    }

    private func cancelDictation() {
        startTimeout?.invalidate()
        if overlay.mode == .listening || overlay.mode == .starting { DictationBridge.post(.cancel) }
        overlay.mode = .hidden
    }

    private func syncDictation() {
        guard hasFullAccess else { return }
        let status = DictationBridge.status
        if status.sessionAlive {
            switch status.state {
            case .recording:
                startTimeout?.invalidate()
                overlay.mode = .listening
                return
            case .transcribing:
                overlay.mode = .transcribing
                return
            case .error:
                overlay.mode = .failed(status.error ?? "Dictation failed")
                return
            case .idle:
                break
            }
        }
        if overlay.mode != .starting { overlay.mode = .hidden }
        if let text = DictationBridge.takeResult(), !text.isEmpty {
            overlay.mode = .hidden
            insertDictation(text)
        }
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
            typeCharacter(s, at: point)
        case .space:
            typeSpace()
        case .backspace:
            backspace()
        case .returnKey:
            lastAutocorrect = nil
            commitWord()
            textDocumentProxy.insertText("\n")
            afterEdit()
        case .shift:
            toggleShift()
        case .page(let next):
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
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        if settings.haptics, hasFullAccess { haptic.impactOccurred(intensity: 0.5) }
    }

    func keyboardViewDeleteWord(_ view: KeyboardView) {
        deleteWord()
    }

    func keyboardViewDidTouchDown(_ view: KeyboardView) {
        if settings.haptics, hasFullAccess { haptic.impactOccurred() }
    }

    func keyboardViewDidLayout(_ view: KeyboardView) {
        if page == .letters, let g = KeyGeometry(frames: view.frames) { geometry = g }
    }
}

// MARK: - SuggestionBarDelegate

extension KeyboardViewController: SuggestionBarDelegate {
    func suggestionBar(_ bar: SuggestionBar, didSelect item: SuggestionBar.Item) {
        guard !currentWord.isEmpty else { return }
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
