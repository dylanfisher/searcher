import AppKit
import Browser
import UniformTypeIdentifiers

/// The row at the top of a pane with its title: the icon and name of the pane's
/// `Pane.titleLocation`, as the tab strip names the pane's tab. A flat translucent bar, the
/// material of 0133's path bar row, that the list's rows scroll under. The focused pane's title is
/// emphasized, in `labelColor` and a heavier weight; the others are dimmed, so the weight says
/// which pane has the focus without the color. A drag over the row goes on to the list or column
/// under it, and a press goes on to the pane, which takes the keys
/// (docs/decisions/0149-pane-titles.md).
@MainActor
final class PaneTitleView: NSVisualEffectView {
    /// As tall as the path bar's row was, and the filter bar is.
    static let height = PathBarView.height
    /// The icon's side, the row icons' in the list.
    static let iconSide: CGFloat = 16
    /// The room between the icon and the name.
    static let iconGap: CGFloat = 4

    /// Holds the icon and the name, and hands drags on to the list under the row.
    let content = StatusBadgeContent()
    let iconView = NSImageView()
    let label = NSTextField(labelWithString: "")

    /// The name shown.
    var title: String { label.stringValue }

    /// Whether the row is the focused pane's.
    var isFocusedPane = false {
        didSet {
            guard isFocusedPane != oldValue else { return }
            showEmphasis()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .headerView
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        // Each update of a drag over the row scrolls the list under it up a row.
        content.scrollsUp = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        // The name says it all; the icon is decoration, as a row's type icon is (0040).
        iconView.setAccessibilityElement(false)
        // A drag over the icon goes on to the list too.
        iconView.unregisterDraggedTypes()
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        label.cell?.usesSingleLineMode = true
        // A narrow pane truncates the name rather than widening the pane.
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for view in [content, iconView, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        addSubview(content)
        content.addSubview(iconView)
        content.addSubview(label)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            iconView.leadingAnchor.constraint(
                equalTo: content.leadingAnchor, constant: Margin.standard),
            iconView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSide),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSide),
            label.leadingAnchor.constraint(
                equalTo: iconView.trailingAnchor, constant: Self.iconGap),
            label.trailingAnchor.constraint(
                lessThanOrEqualTo: content.trailingAnchor, constant: -Margin.standard),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        showEmphasis()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PaneTitleView is built in code")
    }

    /// Shows `location`'s name and its type's icon from `iconCache`, the generic folder's for a
    /// folder and a volume's for a server, so nothing is read from the disk.
    func show(_ location: Location, iconCache: TypeIconCache) {
        if label.stringValue != location.name { label.stringValue = location.name }
        let icon = iconCache.icon(for: location.isFolder ? .folder : .volume)
        if iconView.image !== icon { iconView.image = icon }
    }

    private func showEmphasis() {
        label.textColor = isFocusedPane ? .labelColor : .secondaryLabelColor
        label.font = .systemFont(
            ofSize: NSFont.systemFontSize, weight: isFocusedPane ? .semibold : .regular)
        iconView.alphaValue = isFocusedPane ? 1 : Opacity.dimmed
    }
}
