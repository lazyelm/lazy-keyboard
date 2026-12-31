import UIKit

/// Covers the keys while dictation is running.
final class DictationOverlay: UIView {
    enum Mode: Equatable {
        case hidden
        case starting
        case listening
        case transcribing
        case failed(String)
    }

    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let statusLabel = UILabel()
    private let stopButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let pulse = UIView()

    var mode: Mode = .hidden {
        didSet { if mode != oldValue { render() } }
    }

    /// Extra line under "Listening", used for diagnostics.
    var note: String? {
        didSet { if note != oldValue, mode == .listening { render() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.13, alpha: 1) : UIColor(white: 0.84, alpha: 1) }
        isHidden = true

        pulse.backgroundColor = UIColor.systemRed.withAlphaComponent(0.25)
        pulse.isUserInteractionEnabled = false
        addSubview(pulse)

        statusLabel.textAlignment = .center
        statusLabel.font = .systemFont(ofSize: 16, weight: .medium)
        statusLabel.textColor = .label
        statusLabel.numberOfLines = 2
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.6
        addSubview(statusLabel)

        stopButton.setImage(UIImage(systemName: "stop.fill",
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)), for: .normal)
        stopButton.tintColor = .white
        stopButton.backgroundColor = .systemRed
        stopButton.addTarget(self, action: #selector(stopTapped), for: .touchUpInside)
        addSubview(stopButton)

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        addSubview(cancelButton)

        spinner.hidesWhenStopped = true
        addSubview(spinner)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(76, bounds.height * 0.42)
        statusLabel.frame = CGRect(x: 16, y: 10, width: bounds.width - 32, height: 44)
        stopButton.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2 + 14, width: side, height: side)
        stopButton.layer.cornerRadius = side / 2
        pulse.frame = stopButton.frame.insetBy(dx: -14, dy: -14)
        pulse.layer.cornerRadius = pulse.bounds.width / 2
        spinner.center = stopButton.center
        cancelButton.frame = CGRect(x: 12, y: bounds.height - 44, width: 90, height: 40)
    }

    private func render() {
        isHidden = mode == .hidden
        pulse.layer.removeAllAnimations()
        pulse.isHidden = true
        stopButton.isHidden = true
        spinner.stopAnimating()
        cancelButton.isHidden = false
        switch mode {
        case .hidden:
            break
        case .starting:
            statusLabel.text = "Starting dictation…"
            spinner.startAnimating()
        case .listening:
            statusLabel.text = "Listening — tap to finish" + (note.map { "\n" + $0 } ?? "")
            stopButton.isHidden = false
            pulse.isHidden = false
            pulse.transform = .identity
            UIView.animate(withDuration: 0.9, delay: 0, options: [.repeat, .autoreverse, .allowUserInteraction]) {
                self.pulse.transform = CGAffineTransform(scaleX: 1.25, y: 1.25)
            }
        case .transcribing:
            statusLabel.text = "Transcribing…"
            spinner.startAnimating()
        case .failed(let message):
            statusLabel.text = message
            cancelButton.setTitle("Close", for: .normal)
            return
        }
        cancelButton.setTitle("Cancel", for: .normal)
    }

    @objc private func stopTapped() { onStop?() }
    @objc private func cancelTapped() { onCancel?() }
}
