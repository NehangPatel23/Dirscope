import AppKit

final class PreviewFooterView: NSView {
    static let preferredHeight: CGFloat = 52
    static let bottomInset: CGFloat = 0

    static var totalHeight: CGFloat { preferredHeight + bottomInset }

    var onViewModeChanged: ((PreviewViewMode) -> Void)?
    var onIconZoomChanged: ((Double) -> Void)?
    var onOpenRequested: (() -> Void)?
    var onMoveSelection: ((Int) -> Void)?
    var onActionsMenuRequested: (() -> NSMenu?)?
    var onPathNavigateBack: (() -> Void)?
    var onPathSegmentActivated: ((Int) -> Void)?
    var onExportListing: (() -> Void)?
    var onCancelInFlightWork: (() -> Void)?

    private let pathIcon = NSImageView()
    private let pathSegmentsStack = NSStackView()
    private let pathGroup = NSStackView()
    private let pathPill = NSView()
    private var pathPillCollapsedWidth: NSLayoutConstraint?
    private var pathGroupLeading: NSLayoutConstraint?
    private var pathGroupTrailing: NSLayoutConstraint?
    private var configuredPathComponents: [PathComponent] = []
    private let trailingStack = NSStackView()
    private let viewModeControl = NSSegmentedControl()
    private let navUpButton = NSButton()
    private let navDownButton = NSButton()
    private let zoomOutIcon = NSImageView()
    private let zoomSlider = NSSlider()
    private let zoomInIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let openButton = NSButton(title: "Open with Dirscope…", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let actionsButton = NSButton()
    private let topSeparator = NSBox()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    func configure(
        pathComponents: [PathComponent],
        previewRootURL: URL?,
        filesystemSegmentCount: Int,
        iconMode: Bool,
        statusText: String,
        viewMode: PreviewViewMode,
        showPathBar: Bool,
        iconZoom: Double
    ) {
        let showPath = showPathBar && !pathComponents.isEmpty
        pathPill.isHidden = !showPath
        pathGroup.isHidden = !showPath
        pathPillCollapsedWidth?.isActive = !showPath
        configuredPathComponents = pathComponents
        rebuildPathSegments(
            components: pathComponents,
            previewRootURL: previewRootURL,
            filesystemSegmentCount: filesystemSegmentCount,
            iconMode: iconMode,
            statusText: statusText
        )

        let modeIndex = PreviewViewMode.allCases.firstIndex(of: viewMode) ?? 0
        if viewModeControl.selectedSegment != modeIndex {
            viewModeControl.selectedSegment = modeIndex
        }

        zoomSlider.doubleValue = iconZoom
        statusLabel.stringValue = statusText
        statusLabel.toolTip = statusText
        statusLabel.isHidden = statusText.isEmpty
    }

    func setOpenEnabled(_ enabled: Bool) {
        openButton.isHidden = !enabled
        openButton.isEnabled = enabled
    }

    func setCancelVisible(_ visible: Bool) {
        cancelButton.isHidden = !visible
        cancelButton.isEnabled = visible
    }

    func refreshAppearance() {
        PreviewTheme.refreshChromeBackground(on: self)
        PreviewTheme.applyHairline(topSeparator)
        pathPill.layer?.backgroundColor = PreviewTheme.listBackground.cgColor
        pathPill.layer?.borderColor = PreviewTheme.hairlineColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    private func setup() {
        PreviewTheme.applyChromeBackground(to: self)

        topSeparator.translatesAutoresizingMaskIntoConstraints = false
        PreviewTheme.applyHairline(topSeparator)

        pathPill.translatesAutoresizingMaskIntoConstraints = false
        pathPill.wantsLayer = true
        pathPill.layer?.cornerRadius = 8
        pathPill.layer?.borderWidth = 1
        pathPill.layer?.backgroundColor = PreviewTheme.listBackground.cgColor
        pathPill.layer?.borderColor = PreviewTheme.hairlineColor.cgColor
        pathPill.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        pathPill.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathPillCollapsedWidth = pathPill.widthAnchor.constraint(equalToConstant: 0)

        pathIcon.translatesAutoresizingMaskIntoConstraints = false
        pathIcon.imageScaling = .scaleProportionallyDown
        pathIcon.contentTintColor = PreviewTheme.brandAccent
        pathIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Path")
        pathIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)

        pathSegmentsStack.translatesAutoresizingMaskIntoConstraints = false
        pathSegmentsStack.orientation = .horizontal
        pathSegmentsStack.alignment = .centerY
        pathSegmentsStack.spacing = 2
        pathSegmentsStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pathSegmentsStack.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        pathGroup.translatesAutoresizingMaskIntoConstraints = false
        pathGroup.orientation = .horizontal
        pathGroup.alignment = .centerY
        pathGroup.spacing = 6
        pathGroup.detachesHiddenViews = true
        pathGroup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        trailingStack.orientation = .horizontal
        trailingStack.alignment = .centerY
        trailingStack.spacing = 8
        trailingStack.detachesHiddenViews = true
        trailingStack.translatesAutoresizingMaskIntoConstraints = false
        trailingStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        viewModeControl.segmentCount = 2
        viewModeControl.setLabel("List", forSegment: 0)
        viewModeControl.setLabel("Icons", forSegment: 1)
        viewModeControl.segmentStyle = .rounded
        viewModeControl.trackingMode = .selectOne
        viewModeControl.controlSize = .regular
        viewModeControl.translatesAutoresizingMaskIntoConstraints = false
        viewModeControl.target = self
        viewModeControl.action = #selector(viewModeChanged)
        viewModeControl.setContentCompressionResistancePriority(.required, for: .horizontal)
        viewModeControl.setAccessibilityLabel("View mode")
        viewModeControl.setAccessibilityHelp("Switch between list and icon view")

        configureNavButton(navUpButton, symbol: "chevron.up", description: "Previous item", action: #selector(navigateUp))
        configureNavButton(navDownButton, symbol: "chevron.down", description: "Next item", action: #selector(navigateDown))
        navUpButton.setAccessibilityLabel("Previous item")
        navDownButton.setAccessibilityLabel("Next item")

        configureZoomIcon(zoomOutIcon, symbol: "minus.magnifyingglass", description: "Zoom out")
        configureZoomIcon(zoomInIcon, symbol: "plus.magnifyingglass", description: "Zoom in")

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setAccessibilityLabel("Folder summary")

        zoomSlider.minValue = 0.6
        zoomSlider.maxValue = 1.6
        zoomSlider.translatesAutoresizingMaskIntoConstraints = false
        zoomSlider.target = self
        zoomSlider.action = #selector(zoomChanged)
        zoomSlider.isContinuous = true
        zoomSlider.setAccessibilityLabel("Icon and row zoom")

        openButton.translatesAutoresizingMaskIntoConstraints = false
        openButton.bezelStyle = .rounded
        openButton.controlSize = .regular
        openButton.font = .systemFont(ofSize: 13)
        openButton.target = self
        openButton.action = #selector(openRequested)
        openButton.isHidden = true
        openButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.bezelStyle = .rounded
        cancelButton.controlSize = .regular
        cancelButton.font = .systemFont(ofSize: 13)
        cancelButton.target = self
        cancelButton.action = #selector(cancelRequested)
        cancelButton.isHidden = true
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        cancelButton.setAccessibilityLabel("Cancel in-flight work")

        actionsButton.translatesAutoresizingMaskIntoConstraints = false
        actionsButton.bezelStyle = .flexiblePush
        actionsButton.controlSize = .small
        actionsButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Actions")
        actionsButton.imagePosition = .imageOnly
        actionsButton.toolTip = "Actions"
        actionsButton.target = self
        actionsButton.action = #selector(showActionsMenu)
        actionsButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionsButton.setAccessibilityLabel("Actions")
        actionsButton.setAccessibilityRole(.popUpButton)
        openButton.setAccessibilityLabel("Open with Dirscope")
        pathIcon.setAccessibilityHidden(true)
        zoomOutIcon.setAccessibilityHidden(true)
        zoomInIcon.setAccessibilityHidden(true)

        pathIcon.widthAnchor.constraint(equalToConstant: 14).isActive = true
        pathIcon.heightAnchor.constraint(equalToConstant: 14).isActive = true
        pathGroup.addArrangedSubview(pathIcon)
        pathGroup.addArrangedSubview(pathSegmentsStack)
        trailingStack.addArrangedSubview(cancelButton)
        trailingStack.addArrangedSubview(openButton)
        trailingStack.addArrangedSubview(actionsButton)

        addSubview(topSeparator)
        addSubview(viewModeControl)
        addSubview(navUpButton)
        addSubview(navDownButton)
        addSubview(pathPill)
        pathPill.addSubview(pathGroup)
        addSubview(statusLabel)
        addSubview(zoomOutIcon)
        addSubview(zoomSlider)
        addSubview(zoomInIcon)
        addSubview(trailingStack)

        NSLayoutConstraint.activate([
            topSeparator.topAnchor.constraint(equalTo: topAnchor),
            topSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            topSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            topSeparator.heightAnchor.constraint(equalToConstant: 1),

            viewModeControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            viewModeControl.centerYAnchor.constraint(equalTo: centerYAnchor),
            viewModeControl.widthAnchor.constraint(equalToConstant: 148),

            navUpButton.leadingAnchor.constraint(equalTo: viewModeControl.trailingAnchor, constant: 10),
            navUpButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            navUpButton.widthAnchor.constraint(equalToConstant: 28),
            navUpButton.heightAnchor.constraint(equalToConstant: 24),

            navDownButton.leadingAnchor.constraint(equalTo: navUpButton.trailingAnchor, constant: 4),
            navDownButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            navDownButton.widthAnchor.constraint(equalToConstant: 28),
            navDownButton.heightAnchor.constraint(equalToConstant: 24),

            pathPill.leadingAnchor.constraint(equalTo: navDownButton.trailingAnchor, constant: 12),
            pathPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pathPill.heightAnchor.constraint(equalToConstant: 28),
            {
                let minWidth = pathPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 72)
                minWidth.priority = .defaultHigh
                return minWidth
            }(),
            pathPill.trailingAnchor.constraint(lessThanOrEqualTo: statusLabel.leadingAnchor, constant: -12),

            pathGroup.centerYAnchor.constraint(equalTo: pathPill.centerYAnchor),

            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: zoomOutIcon.leadingAnchor, constant: -14),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220),

            zoomSlider.centerYAnchor.constraint(equalTo: centerYAnchor),
            zoomSlider.trailingAnchor.constraint(equalTo: trailingStack.leadingAnchor, constant: -38),
            zoomSlider.widthAnchor.constraint(equalToConstant: 108),

            zoomOutIcon.centerYAnchor.constraint(equalTo: zoomSlider.centerYAnchor),
            zoomOutIcon.trailingAnchor.constraint(equalTo: zoomSlider.leadingAnchor, constant: -6),
            zoomOutIcon.widthAnchor.constraint(equalToConstant: 16),
            zoomOutIcon.heightAnchor.constraint(equalToConstant: 16),

            zoomInIcon.centerYAnchor.constraint(equalTo: zoomSlider.centerYAnchor),
            zoomInIcon.leadingAnchor.constraint(equalTo: zoomSlider.trailingAnchor, constant: 6),
            zoomInIcon.widthAnchor.constraint(equalToConstant: 16),
            zoomInIcon.heightAnchor.constraint(equalToConstant: 16),

            trailingStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            trailingStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            heightAnchor.constraint(equalToConstant: Self.preferredHeight)
        ])

        zoomInIcon.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -12).isActive = true

        pathGroupLeading = pathGroup.leadingAnchor.constraint(equalTo: pathPill.leadingAnchor, constant: 10)
        pathGroupTrailing = pathGroup.trailingAnchor.constraint(equalTo: pathPill.trailingAnchor, constant: -10)
        pathGroupLeading?.priority = .required
        pathGroupTrailing?.priority = .required
        pathGroupLeading?.isActive = true
        pathGroupTrailing?.isActive = true
    }

    private func configureNavButton(_ button: NSButton, symbol: String, description: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.bezelStyle = .flexiblePush
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        button.imagePosition = .imageOnly
        button.toolTip = description
        button.target = self
        button.action = action
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func configureZoomIcon(_ view: NSImageView, symbol: String, description: String) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.imageScaling = .scaleProportionallyDown
        view.contentTintColor = .secondaryLabelColor
        view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
    }

    private func rebuildPathSegments(
        components: [PathComponent],
        previewRootURL: URL?,
        filesystemSegmentCount: Int,
        iconMode: Bool,
        statusText: String
    ) {
        pathSegmentsStack.arrangedSubviews.forEach { view in
            pathSegmentsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let visible = truncatedPathComponents(components)
        for (visibleIndex, entry) in visible.enumerated() where !entry.component.name.isEmpty {
            let index = entry.index
            let component = entry.component
            if visibleIndex > 0 {
                let separator = NSTextField(labelWithString: "›")
                separator.font = .systemFont(ofSize: 11, weight: .medium)
                separator.textColor = .tertiaryLabelColor
                separator.setContentHuggingPriority(.required, for: .horizontal)
                pathSegmentsStack.addArrangedSubview(separator)
            }

            if entry.isEllipsis {
                let ellipsis = NSTextField(labelWithString: "…")
                ellipsis.font = .systemFont(ofSize: 12, weight: .medium)
                ellipsis.textColor = .tertiaryLabelColor
                ellipsis.toolTip = components.map(\.name).joined(separator: " / ")
                ellipsis.setContentHuggingPriority(.required, for: .horizontal)
                pathSegmentsStack.addArrangedSubview(ellipsis)
                continue
            }

            let navigable = component.isNavigable(
                previewRootURL: previewRootURL,
                index: index,
                filesystemSegmentCount: filesystemSegmentCount,
                iconMode: iconMode
            )

            let button = NSButton(title: component.name, target: self, action: #selector(pathSegmentPressed(_:)))
            button.tag = index
            button.isBordered = false
            button.font = .systemFont(ofSize: 12, weight: navigable ? .medium : .regular)
            button.contentTintColor = navigable ? .labelColor : .secondaryLabelColor
            button.toolTip = statusText
            button.isEnabled = navigable
            button.setButtonType(.momentaryChange)
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            button.setContentCompressionResistancePriority(index == components.count - 1 ? .defaultHigh : .defaultLow, for: .horizontal)
            (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingMiddle
            let pathHint = navigable ? "Navigate to \(component.name)" : component.name
            button.setAccessibilityLabel(pathHint)
            button.setAccessibilityRole(.button)
            if !statusText.isEmpty {
                button.setAccessibilityHelp(statusText)
            }
            pathSegmentsStack.addArrangedSubview(button)
        }
    }

    private struct VisiblePathEntry {
        let index: Int
        let component: PathComponent
        let isEllipsis: Bool
    }

    private func truncatedPathComponents(_ components: [PathComponent]) -> [VisiblePathEntry] {
        let named = components.enumerated().filter { !$0.element.name.isEmpty }
        guard named.count > 4 else {
            return named.map { VisiblePathEntry(index: $0.offset, component: $0.element, isEllipsis: false) }
        }
        let tail = named.suffix(3)
        var visible: [VisiblePathEntry] = [
            VisiblePathEntry(
                index: -1,
                component: PathComponent(name: "…", url: nil, icon: nil),
                isEllipsis: true
            )
        ]
        visible.append(contentsOf: tail.map { VisiblePathEntry(index: $0.offset, component: $0.element, isEllipsis: false) })
        return visible
    }

    @objc private func viewModeChanged() {
        let mode = PreviewViewMode.allCases[viewModeControl.selectedSegment]
        PreviewSettings.viewMode = mode
        onViewModeChanged?(mode)
    }

    @objc private func zoomChanged() {
        PreviewSettings.iconZoom = zoomSlider.doubleValue
        onIconZoomChanged?(zoomSlider.doubleValue)
    }

    @objc private func openRequested() {
        onOpenRequested?()
    }

    @objc private func cancelRequested() {
        onCancelInFlightWork?()
    }

    @objc private func navigateUp() {
        onMoveSelection?(-1)
    }

    @objc private func navigateDown() {
        onMoveSelection?(1)
    }

    @objc private func pathSegmentPressed(_ sender: NSButton) {
        onPathSegmentActivated?(sender.tag)
    }

    @objc private func showActionsMenu() {
        guard let menu = onActionsMenuRequested?() else { return }
        let point = NSPoint(x: actionsButton.bounds.minX, y: actionsButton.bounds.maxY + 4)
        menu.popUp(positioning: nil, at: point, in: actionsButton)
    }
}

struct PathComponent {
    let name: String
    let url: URL?
    let icon: NSImage?

    func isNavigable(
        previewRootURL: URL?,
        index: Int,
        filesystemSegmentCount: Int,
        iconMode: Bool
    ) -> Bool {
        if index >= filesystemSegmentCount {
            return iconMode
        }
        guard let previewRootURL, let url else { return false }
        let rootPath = previewRootURL.standardizedFileURL.path
        let segmentPath = url.standardizedFileURL.path
        if rootPath.hasPrefix(segmentPath + "/") { return false }
        return segmentPath == rootPath || segmentPath.hasPrefix(rootPath + "/")
    }

    static func build(for url: URL, isArchive: Bool, iconDrillTitles: [String] = []) -> [PathComponent] {
        var components: [PathComponent] = []
        components.append(PathComponent(
            name: FileManager.default.displayName(atPath: "/"),
            url: URL(fileURLWithPath: "/"),
            icon: NSImage(named: NSImage.computerName)
        ))

        if isArchive {
            for part in url.deletingLastPathComponent().pathComponents where part != "/" {
                components.append(PathComponent(
                    name: part,
                    url: nil,
                    icon: NSImage(named: NSImage.folderName)
                ))
            }
            components.append(PathComponent(
                name: url.lastPathComponent,
                url: url,
                icon: NSImage(named: NSImage.multipleDocumentsName)
            ))
        } else {
            var current = url
            var chain: [PathComponent] = []
            while current.path != "/" {
                chain.insert(PathComponent(
                    name: current.lastPathComponent,
                    url: current,
                    icon: NSImage(named: NSImage.folderName)
                ), at: 0)
                current.deleteLastPathComponent()
            }
            components.append(contentsOf: chain)
        }

        for title in iconDrillTitles {
            components.append(PathComponent(
                name: title,
                url: nil,
                icon: NSImage(named: NSImage.folderName)
            ))
        }

        return components
    }
}
