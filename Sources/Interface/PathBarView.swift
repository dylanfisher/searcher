import AppKit
import Browser

/// The focused pane's folder as a row of buttons in the window's status bar: the volume, then each
/// folder down to the pane's; for a folder in a server's share, the server, then each folder from
/// the share down (`Pane.ancestors`). Clicking a place above the pane's reports it with the child
/// on the way down, so the pane can select the place it came from; Cmd-clicking any place, the
/// pane's own too, asks for it in a new tab.
/// When the row doesn't fit, the folders between the ends shrink first; the bar's intrinsic width
/// is the row with every segment as narrow as it goes. A segment under the mouse gets a rounded
/// grey highlight and, if it was shrunk, its full width while the others give way, as in Finder's
/// path bar. Which segment is under the mouse is read from the row as it lies with none expanded,
/// so expanding one never moves the mouse onto another. A segment still shrunk has its full name
/// as a tooltip.
///
/// It shows only the location and volume name it's given, and no icons, so it makes no
/// file-system call.
@MainActor
final class PathBarView: NSView {
    static let height: CGFloat = 28
    /// What VoiceOver calls the bar, before it reads the segments in it.
    static let label = "Path"
    /// The narrowest a segment gets before the ends shrink: about a letter and an ellipsis.
    static let minimumSegmentWidth: CGFloat = 32
    /// How far the hover highlight reaches above and below a segment's title.
    private static let highlightOutset: CGFloat = 2
    /// Room on each side of a chevron, so it doesn't touch a highlight.
    private static let separatorPadding: CGFloat = 1
    private static let font = NSFont.smallSystem

    /// Runs with the clicked folder and the name of its child on the path to the pane's folder.
    var onSelect: (@MainActor (Location, String) -> Void)?
    /// Runs with the Cmd-clicked folder.
    var onOpenInNewTab: (@MainActor (Location) -> Void)?
    /// The modifier keys held in the click being handled. Tests replace it.
    var currentModifierFlags: @MainActor () -> NSEvent.ModifierFlags = {
        NSApp?.currentEvent?.modifierFlags ?? []
    }

    /// Whether the titles are drawn in the label color, for a window that is key or main, rather
    /// than the secondary label color. Only the color changes, so no segment moves.
    var isEmphasized = false {
        didSet {
            guard isEmphasized != oldValue else { return }
            for segment in segments {
                segment.contentTintColor = titleColor
            }
        }
    }
    private var titleColor: NSColor { isEmphasized ? .labelColor : .secondaryLabelColor }

    /// The location shown; nil until the first `show`.
    private(set) var location: Location?
    private(set) var segments: [NSButton] = []
    private var rootVolumeName: String?
    private var ancestors: [Location] = []
    private var separators: [NSImageView] = []
    /// The separators' sizes and the segments' natural widths, measured once for each row shown:
    /// the mouse's every move over the bar reads them. Measured again when the appearance or the
    /// backing scale changes, which can change a segment's size.
    private var measures: (separatorSizes: [NSSize], natural: [CGFloat])?

    /// The index of the segment the button is down on, if any. Its cell's highlight redraws the
    /// bar (`SegmentCell`).
    private var pressedSegment: Int? { segments.firstIndex(where: \.isHighlighted) }

    /// The index of the segment under the mouse, if any.
    private(set) var hoveredSegment: Int? {
        didSet {
            guard hoveredSegment != oldValue else { return }
            needsDisplay = true
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // A row too long even at the minimum widths runs past the edge; keep it inside the bar.
        clipsToBounds = true
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(Self.label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PathBarView is built in code")
    }

    /// Shows `ancestors`, the pane's place last (`Pane.ancestors`), with `rootVolumeName` as the
    /// title of `/` and a server's name as its own. Does nothing if both are shown.
    func show(_ ancestors: [Location], rootVolumeName: String) {
        guard ancestors != self.ancestors || rootVolumeName != self.rootVolumeName else { return }
        location = ancestors.last
        self.rootVolumeName = rootVolumeName
        for view in segments + separators {
            view.removeFromSuperview()
        }
        self.ancestors = ancestors
        measures = nil
        hoveredSegment = nil
        segments = ancestors.enumerated().map { index, ancestor in
            // `/` is titled by its volume; a server, first in a share's bar, by its name.
            // Made as `NSButton(title:target:action:)` makes a button, without the bordered
            // button it sizes to fit, which costs a layout of a view graph for each segment;
            // `layout` sizes the segment.
            let button = Segment(frame: .zero)
            button.title = index == 0 && ancestor.isFolder ? rootVolumeName : ancestor.name
            button.target = self
            button.action = #selector(segmentClicked(_:))
            button.imageScaling = .scaleProportionallyDown
            button.isBordered = false
            button.font = Self.font
            button.contentTintColor = titleColor
            button.lineBreakMode = .byTruncatingMiddle
            button.tag = index
            return button
        }
        let chevron = NSImage.symbol(
            NSImage.chevronRightSymbol,
            configuration: .init(pointSize: Self.font.pointSize, weight: .semibold, scale: .small))
        separators = segments.dropFirst().map { _ in
            let separator = NSImageView(image: chevron)
            separator.contentTintColor = .tertiaryLabelColor
            // Drawing between the buttons, with nothing for VoiceOver to read.
            separator.setAccessibilityElement(false)
            separator.cell?.setAccessibilityElement(false)
            return separator
        }
        for view in segments + separators {
            addSubview(view)
        }
        // The highlight reaches past its segment, so removing the segment leaves part of it.
        needsDisplay = true
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        remeasure()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        remeasure()
    }

    private func remeasure() {
        measures = nil
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    /// As wide as the row with every segment at its narrowest: the width it can't shrink below
    /// without clipping. No intrinsic height.
    override var intrinsicContentSize: NSSize {
        let (separatorSizes, natural) = measured()
        let width =
            2 * Margin.standard + separatorSizes.map(\.width).reduce(0, +)
            + natural.map { min($0, Self.minimumSegmentWidth) }.reduce(0, +)
        return NSSize(width: width, height: NSView.noIntrinsicMetric)
    }

    override func mouseEntered(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSegment = nil
    }

    /// Hovers the segment whose span holds `point` with no segment expanded, or none over a
    /// separator or past the ends. Expanding a segment only shrinks the others, so its left edge
    /// is at or left of where it lies unexpanded and its right edge at or right of it: the mouse
    /// stays over the segment it expanded, and clicks reach that segment.
    func hover(at point: NSPoint) {
        let row = row(expanding: nil)
        hoveredSegment = segments.indices.first {
            point.x >= row.minXs[$0] && point.x < row.minXs[$0] + row.widths[$0]
        }
    }

    /// The segments' widths and left edges with the one at `expanding` given its room, the
    /// separators' sizes, and the segments' natural widths.
    private func row(expanding: Int?) -> (
        widths: [CGFloat], minXs: [CGFloat], separatorSizes: [NSSize], natural: [CGFloat]
    ) {
        let (separatorSizes, natural) = measured()
        let widths = Self.widths(
            natural: natural,
            available: bounds.width - 2 * Margin.standard
                - separatorSizes.map(\.width).reduce(0, +),
            minimum: Self.minimumSegmentWidth, expanding: expanding)
        var minXs: [CGFloat] = []
        var x = Margin.standard
        for index in segments.indices {
            if index > 0 {
                x += separatorSizes[index - 1].width
            }
            minXs.append(x)
            x += widths[index]
        }
        return (widths, minXs, separatorSizes, natural)
    }

    /// `measures`, measured if they aren't.
    private func measured() -> (separatorSizes: [NSSize], natural: [CGFloat]) {
        if let measures { return measures }
        // A view's intrinsic size is its alignment rect, which can be smaller than the frame its
        // content needs, so each separator gets the frame around that rect.
        let separatorSizes = separators.map {
            let size = $0.frame(
                forAlignmentRect: NSRect(origin: .zero, size: $0.intrinsicContentSize)
            ).size
            return NSSize(width: ceil(size.width) + 2 * Self.separatorPadding, height: size.height)
        }
        let natural = segments.map { ceil($0.intrinsicContentSize.width) }
        measures = (separatorSizes, natural)
        return (separatorSizes, natural)
    }

    override func layout() {
        super.layout()
        let (widths, minXs, separatorSizes, natural) = row(expanding: hoveredSegment)
        let oldFrames = segments.map(\.frame)
        defer {
            // A highlight drawn at a segment's old frame would stay behind.
            if segments.map(\.frame) != oldFrames { needsDisplay = true }
        }
        for (index, segment) in segments.enumerated() {
            segment.toolTip = widths[index] < natural[index] ? segment.title : nil
            // At its own height, so its baseline offset is where the title is drawn.
            let height = ceil(segment.intrinsicContentSize.height)
            segment.frame = NSRect(
                x: minXs[index], y: floor((bounds.height - height) / 2), width: widths[index],
                height: height)
        }
        // Centered on the middle of a capital letter rather than on the bar, so the chevrons sit
        // level with the titles at any font size.
        guard let first = segments.first else { return }
        let baseline = first.frame.maxY - first.firstBaselineOffsetFromTop
        let textMiddle = baseline + Self.font.capHeight / 2
        for (index, separator) in separators.enumerated() {
            let height = ceil(separatorSizes[index].height)
            separator.frame = NSRect(
                x: segments[index].frame.maxX, y: (textMiddle - height / 2).rounded(),
                width: separatorSizes[index].width, height: height)
        }
    }

    /// Where the highlight is drawn: behind the pressed segment, or else the hovered one.
    var highlightFrame: NSRect? {
        (pressedSegment ?? hoveredSegment).map {
            segments[$0].frame.insetBy(dx: 0, dy: -Self.highlightOutset)
        }
    }

    /// The highlight's color: `HoverButton`'s pressed fill while a segment is held, its hover
    /// fill under the mouse (docs/decisions/0110-interaction-states.md).
    var highlightFill: NSColor? {
        if pressedSegment != nil { return HoverButton.pressedFill }
        return hoveredSegment == nil ? nil : HoverButton.hoverFill
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let frame = highlightFrame, let fill = highlightFill else { return }
        fill.setFill()
        HoverButton.shape(frame).fill()
    }

    /// Each segment's width when `natural` must fit in `available`. The segments between the ends
    /// shrink to `minimum` first, the one nearest the root first, then the root, then the last.
    /// Widths that still don't fit stay at the minimum, and the bar clips the row. The segment at
    /// `expanding`, the hovered one, shrinks only after all the others are at the minimum.
    nonisolated static func widths(
        natural: [CGFloat], available: CGFloat, minimum: CGFloat, expanding: Int? = nil
    ) -> [CGFloat] {
        var widths = natural
        var excess = natural.reduce(0, +) - available
        let order =
            (Array(natural.indices.dropFirst().dropLast()) + (natural.isEmpty ? [] : [0])
            + (natural.count > 1 ? [natural.count - 1] : []))
            .filter { $0 != expanding } + (expanding.map { [$0] } ?? [])
        for index in order where excess > 0 {
            let cut = min(excess, max(widths[index] - minimum, 0))
            widths[index] -= cut
            excess -= cut
        }
        return widths
    }

    /// A segment, which rings the shape its highlight takes when it has the keys. It takes them
    /// only as any button does, with keyboard navigation on in System Settings, as Finder's path
    /// bar does.
    private final class Segment: NSButton {
        override class var cellClass: AnyClass? {
            get { SegmentCell.self }
            set {}
        }

        override var focusRingMaskBounds: NSRect {
            bounds.insetBy(dx: 0, dy: -PathBarView.highlightOutset)
        }

        override func drawFocusRingMask() {
            HoverButton.shape(focusRingMaskBounds).fill()
        }
    }

    /// A press highlights the segment's cell, not the segment, so the cell tells the bar, which
    /// draws the pressed fill behind it.
    private final class SegmentCell: NSButtonCell {
        override var isHighlighted: Bool {
            didSet {
                if isHighlighted != oldValue { controlView?.superview?.needsDisplay = true }
            }
        }
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        let index = sender.tag
        if currentModifierFlags().contains(.command) {
            onOpenInNewTab?(ancestors[index])
            return
        }
        guard index < ancestors.count - 1 else { return }
        onSelect?(ancestors[index], ancestors[index + 1].name)
    }
}
