import AppKit

/// A window's status bar along its bottom edge: the focused pane's path on the left and one line
/// of secondary text on the right, such as "6 items, 789.74 GB available", as Finder's status
/// bar says it (docs/decisions/0131-status-bar.md,
/// docs/decisions/0144-path-in-the-status-bar.md). The path gets the width the line and a gap
/// leave, and shrinks its folders as it does anywhere; only once it is as narrow as it goes
/// does the line truncate. It shows what it's given and draws no background: the window places
/// it where the system draws its bottom bar.
@MainActor
final class StatusBarView: NSView {
    /// Finder's status bar is as tall as the path bar.
    static let height = PathBarView.height
    /// The least room between the path bar's end and the line.
    static let pathGap = Margin.standard

    let pathBar = PathBarView()
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.font = .smallSystem
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.lineBreakMode = .byTruncatingTail
        // The line keeps its width while the path can shrink: the path's intrinsic width is its
        // narrowest row, which resists more than the line does. Both stay below the window's
        // own size, so neither sets how narrow the window can be.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pathBar.setContentCompressionResistancePriority(
            .dragThatCannotResizeWindow, for: .horizontal)
        pathBar.setContentHuggingPriority(.init(1), for: .horizontal)
        for view in [pathBar, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            pathBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            pathBar.topAnchor.constraint(equalTo: topAnchor),
            pathBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(
                equalTo: pathBar.trailingAnchor, constant: Self.pathGap),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Margin.standard),
            // Narrower than the path's narrowest, the gap and the margin, the line is empty and
            // the path gives way below its narrowest and clips.
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 0),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("StatusBarView is built in code")
    }

    /// The line shown.
    var text: String {
        get { label.stringValue }
        set {
            if label.stringValue != newValue { label.stringValue = newValue }
        }
    }
}
