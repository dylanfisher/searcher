import AppKit
import Browser

/// One run of a user command in the operations panel: its title, a moving bar while it runs,
/// and a button that stops it. A failed run shows why, with the end of what the program wrote
/// to stderr, and the button clears its row instead (docs/decisions/0141-config-commands.md).
/// A stopped run whose work may go on, as a Quick Action's, says the work may still finish and
/// keeps its row until cleared (docs/decisions/0147-quick-actions.md).
@MainActor
final class CommandRunRowView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let bar = NSProgressIndicator()
    /// Stop while the run is unfinished, Clear once it has failed.
    let stopButton = HoverButton()

    var onStop: @MainActor () -> Void = {}
    var onClear: @MainActor () -> Void = {}

    /// What a stopped run whose work may outlive it says under its title.
    static let mayStillFinish = "It may still finish."

    /// The phase shown; nil before the first.
    private var phase: CommandRuns.Phase?

    init() {
        super.init(frame: .zero)
        buildContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CommandRunRowView is built in code")
    }

    func show(_ run: CommandRuns.Run) {
        guard run.phase != phase else { return }
        phase = run.phase
        switch run.phase {
        case .running:
            titleLabel.stringValue = "Running “\(run.title)”"
            detailLabel.stringValue = ""
        case .stopping:
            titleLabel.stringValue = "Running “\(run.title)”"
            detailLabel.stringValue = "Stopping…"
        case .stopped:
            titleLabel.stringValue = "Stopped waiting for “\(run.title)”"
            detailLabel.stringValue = Self.mayStillFinish
        case .failed(let failure):
            titleLabel.stringValue = "“\(run.title)” \(failure.reason)"
            detailLabel.stringValue = failure.errors
        }
        let isFailed = Self.isFailed(run.phase)
        let isEnded = isFailed || run.phase == .stopped
        detailLabel.isHidden = detailLabel.stringValue.isEmpty
        detailLabel.textColor = isFailed ? Dialog.errorColor : .secondaryLabelColor
        titleLabel.textColor = isFailed ? Dialog.errorColor : .labelColor
        bar.isHidden = isEnded
        if isEnded {
            bar.stopAnimation(nil)
        } else {
            bar.startAnimation(nil)
            IndeterminateBars.align(bar)
        }
        stopButton.isEnabled = run.phase != .stopping
        stopButton.image = .symbol(isEnded ? "xmark" : "stop.circle.fill")
        stopButton.setAccessibilityLabel(isEnded ? "Clear" : "Stop")
    }

    static func isFailed(_ phase: CommandRuns.Phase) -> Bool {
        if case .failed = phase { return true }
        return false
    }

    @objc private func stopClicked(_ sender: NSButton) {
        if let phase, Self.isFailed(phase) || phase == .stopped { onClear() } else { onStop() }
    }

    private func buildContent() {
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The end of stderr, as the program wrote it, a line to each line.
        detailLabel.font = .monospacedSystemFont(
            ofSize: NSFont.smallSystemFontSize, weight: .regular)
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detailLabel.isSelectable = true
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = true
        stopButton.target = self
        stopButton.action = #selector(stopClicked(_:))
        let text = NSStackView(views: [titleLabel, bar, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [text, stopButton])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        // The panel keeps the room above, below and between rows, as for a file operation's.
        row.edgeInsets = NSEdgeInsets(
            top: 0, left: Margin.standard, bottom: 0, right: Margin.standard)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            bar.widthAnchor.constraint(equalTo: text.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: text.widthAnchor),
        ])
    }
}
