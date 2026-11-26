import AppKit
import Observation

/// Pure AppKit popover content controller replacing the SwiftUI menu panel to eliminate
/// SwiftUI/AttributeGraph/Metal memory overhead while keeping live reactive updates.
@MainActor
final class MenuPanelViewController: NSViewController {
    private static let panelWidth: CGFloat = 420
    private static let maxScrollHeight: CGFloat = 500

    private let model: AppModel
    private var isObserving = false

    private let rootStack = NSStackView()
    private let unsupportedBanner = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private let scrollView = NSScrollView()
    private let scrollContentStack = NSStackView()
    private var scrollHeightConstraint: NSLayoutConstraint?

    private var cardsByUUID: [String: DisplayCardView] = [:]
    private let turnedOffSection = TurnedOffSectionView()

    private let keepOffCheckbox = NSButton(checkboxWithTitle: "Keep turned-off displays off after restart", target: nil, action: nil)
    private let launchAtLoginCheckbox = NSButton(checkboxWithTitle: "Launch at login", target: nil, action: nil)
    private let footerErrorLabel = NSTextField(wrappingLabelWithString: "")

    init(model: AppModel) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.panelWidth, height: 200))
        container.translatesAutoresizingMaskIntoConstraints = false
        view = container

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootStack)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: Self.panelWidth),
            rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
        ])

        setupHeader()
        setupUnsupportedBanner()

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        rootStack.addArrangedSubview(emptyLabel)

        setupScrollArea()

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(divider)
        divider.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        setupFooter()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        isObserving = true
        observeAndRender()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        isObserving = false
    }

    private func setupHeader() {
        let title = NSTextField(labelWithString: "S-Display")
        title.font = .systemFont(ofSize: 17, weight: .bold)

        let refreshButton = NSButton(title: "", target: self, action: #selector(refreshClicked))
        refreshButton.isBordered = false
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh displays")
        refreshButton.toolTip = "Refresh displays"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [title, spacer, refreshButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func setupUnsupportedBanner() {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        icon.contentTintColor = .systemOrange

        let label = NSTextField(wrappingLabelWithString: "Turning displays off isn't available on this Mac.")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .systemOrange
        label.preferredMaxLayoutWidth = 360

        unsupportedBanner.orientation = .horizontal
        unsupportedBanner.alignment = .centerY
        unsupportedBanner.spacing = 6
        unsupportedBanner.addArrangedSubview(icon)
        unsupportedBanner.addArrangedSubview(label)
        unsupportedBanner.isHidden = model.blackOut.isSupported
        rootStack.addArrangedSubview(unsupportedBanner)
    }

    private func setupScrollArea() {
        let documentView = FlippedView()
        documentView.translatesAutoresizingMaskIntoConstraints = false

        scrollContentStack.orientation = .vertical
        scrollContentStack.alignment = .leading
        scrollContentStack.spacing = 12
        scrollContentStack.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(scrollContentStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = documentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let contentWidth = Self.panelWidth - 32
        NSLayoutConstraint.activate([
            documentView.widthAnchor.constraint(equalToConstant: contentWidth),
            scrollContentStack.topAnchor.constraint(equalTo: documentView.topAnchor),
            scrollContentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor),
            scrollContentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor),
            scrollContentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor),
        ])

        rootStack.addArrangedSubview(scrollView)
        scrollView.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        let heightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 0)
        heightConstraint.isActive = true
        scrollHeightConstraint = heightConstraint
    }

    private func setupFooter() {
        let footer = NSStackView()
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let turnAllOnButton = NSButton(title: "Turn all displays on  ⌃⌥⌘0", target: self, action: #selector(turnAllOnClicked))
        turnAllOnButton.bezelStyle = .rounded
        turnAllOnButton.setAccessibilityLabel("Turn all displays on")
        turnAllOnButton.setAccessibilityHelp("Shortcut: Control-Option-Command-0")
        turnAllOnButton.toolTip = "⌃⌥⌘B turns off the display under the pointer."
        footer.addArrangedSubview(turnAllOnButton)
        turnAllOnButton.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true

        keepOffCheckbox.font = .systemFont(ofSize: 13)
        keepOffCheckbox.target = self
        keepOffCheckbox.action = #selector(keepOffToggled(_:))
        footer.addArrangedSubview(keepOffCheckbox)

        launchAtLoginCheckbox.font = .systemFont(ofSize: 13)
        launchAtLoginCheckbox.target = self
        launchAtLoginCheckbox.action = #selector(launchAtLoginToggled(_:))
        footer.addArrangedSubview(launchAtLoginCheckbox)

        footerErrorLabel.font = .systemFont(ofSize: 12)
        footerErrorLabel.textColor = .systemRed
        footerErrorLabel.preferredMaxLayoutWidth = 388
        footerErrorLabel.isHidden = true
        footer.addArrangedSubview(footerErrorLabel)

        let turnAllOnAndQuit = NSButton(title: "Turn All On & Quit", target: self, action: #selector(turnAllOnAndQuitClicked))
        turnAllOnAndQuit.bezelStyle = .rounded

        let quitButton = NSButton(title: "Quit", target: self, action: #selector(quitClicked))
        quitButton.bezelStyle = .rounded
        quitButton.keyEquivalent = "q"
        quitButton.keyEquivalentModifierMask = .command

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let quitRow = NSStackView(views: [turnAllOnAndQuit, spacer, quitButton])
        quitRow.orientation = .horizontal
        quitRow.alignment = .centerY
        quitRow.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(quitRow)
        quitRow.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true
    }

    private func observeAndRender() {
        guard isObserving else { return }
        withObservationTracking {
            render()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeAndRender()
            }
        }
    }

    private func render() {
        let displays = model.registry.displays
        let viewableDisplays = displays.filter(\.isViewable)
        let hasLoaded = model.registry.hasLoaded
        let offRecords = model.blackOut.offRecords
        let isEmpty = viewableDisplays.isEmpty && offRecords.isEmpty

        // Read every observed state that affects card/footer rendering so observation stays subscribed.
        _ = model.blackOut.busy
        _ = model.blackOut.errors
        _ = model.resolution.busy
        _ = model.resolution.errors
        _ = model.hiDPI.busy
        _ = model.hiDPI.errors
        _ = model.hiDPI.installedEntries

        unsupportedBanner.isHidden = model.blackOut.isSupported
        emptyLabel.isHidden = !isEmpty
        if isEmpty {
            emptyLabel.stringValue = hasLoaded ? "No displays found." : "Detecting displays…"
        }

        scrollView.isHidden = isEmpty
        updateDisplayCards(viewableDisplays)

        if offRecords.isEmpty {
            if turnedOffSection.superview != nil {
                scrollContentStack.removeArrangedSubview(turnedOffSection)
                turnedOffSection.removeFromSuperview()
            }
        } else {
            turnedOffSection.update(model: model, records: offRecords)
            if turnedOffSection.superview == nil {
                scrollContentStack.addArrangedSubview(turnedOffSection)
                turnedOffSection.widthAnchor.constraint(equalTo: scrollContentStack.widthAnchor).isActive = true
            }
        }

        keepOffCheckbox.state = model.blackOut.keepOffAfterRestart ? .on : .off
        launchAtLoginCheckbox.state = model.launchAtLogin ? .on : .off
        let footerErrors = [model.launchAtLoginError, model.quitError].compactMap { $0 }
        footerErrorLabel.stringValue = footerErrors.joined(separator: "\n")
        footerErrorLabel.isHidden = footerErrors.isEmpty

        updateLayoutSize()
    }

    private func updateDisplayCards(_ viewableDisplays: [DisplayInfo]) {
        let activeUUIDs = Set(viewableDisplays.map(\.uuid))
        for (uuid, card) in cardsByUUID where !activeUUIDs.contains(uuid) {
            scrollContentStack.removeArrangedSubview(card)
            card.removeFromSuperview()
            cardsByUUID[uuid] = nil
        }

        for (index, display) in viewableDisplays.enumerated() {
            let card: DisplayCardView
            if let existing = cardsByUUID[display.uuid] {
                existing.update(display: display)
                card = existing
            } else {
                let created = DisplayCardView(model: model, display: display) { [weak self] in
                    self?.updateLayoutSize()
                }
                cardsByUUID[display.uuid] = created
                card = created
            }

            let arranged = scrollContentStack.arrangedSubviews
            if index >= arranged.count || arranged[index] !== card {
                if card.superview != nil {
                    scrollContentStack.removeArrangedSubview(card)
                }
                scrollContentStack.insertArrangedSubview(card, at: min(index, scrollContentStack.arrangedSubviews.count))
                card.widthAnchor.constraint(equalTo: scrollContentStack.widthAnchor).isActive = true
            }
        }
    }

    private func updateLayoutSize() {
        if !scrollView.isHidden {
            scrollContentStack.layoutSubtreeIfNeeded()
            let contentHeight = scrollContentStack.fittingSize.height
            let targetScrollHeight = min(contentHeight, Self.maxScrollHeight)
            scrollHeightConstraint?.constant = targetScrollHeight
            scrollView.hasVerticalScroller = contentHeight > Self.maxScrollHeight
        } else {
            scrollHeightConstraint?.constant = 0
        }

        view.layoutSubtreeIfNeeded()
        let target = NSSize(width: Self.panelWidth, height: max(view.fittingSize.height, 80))
        if preferredContentSize != target {
            preferredContentSize = target
        }
    }

    @objc private func refreshClicked() {
        model.registry.refresh()
    }

    @objc private func keepOffToggled(_ sender: NSButton) {
        model.blackOut.keepOffAfterRestart = (sender.state == .on)
    }

    @objc private func launchAtLoginToggled(_ sender: NSButton) {
        model.setLaunchAtLogin(sender.state == .on)
    }

    @objc private func turnAllOnClicked() {
        Task { await model.blackOut.turnAllOn() }
    }

    @objc private func turnAllOnAndQuitClicked() {
        model.quit(turningDisplaysOn: true)
    }

    @objc private func quitClicked() {
        model.quit(turningDisplaysOn: false)
    }
}

@MainActor
private final class TurnedOffSectionView: NSView {
    private let stack = NSStackView()
    private let rowsStack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: "Turned off")
        heading.font = .systemFont(ofSize: 13, weight: .medium)
        heading.textColor = .secondaryLabelColor

        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 6
        rowsStack.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(heading)
        stack.addArrangedSubview(rowsStack)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(model: AppModel, records: [OffDisplayRecord]) {
        for view in rowsStack.arrangedSubviews {
            rowsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        for record in records {
            let row = TurnedOffRowView(model: model, record: record)
            rowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
    }
}

@MainActor
private final class TurnedOffRowView: NSView {
    private let model: AppModel
    private let record: OffDisplayRecord

    init(model: AppModel, record: OffDisplayRecord) {
        self.model = model
        self.record = record
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let busy = model.blackOut.busy.contains(record.uuid)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "display", accessibilityDescription: nil)
        icon.contentTintColor = .tertiaryLabelColor

        let nameLabel = NSTextField(labelWithString: record.name)
        nameLabel.font = .systemFont(ofSize: 14)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let turnOnButton = NSButton(title: "Turn On", target: self, action: #selector(turnOnClicked))
        turnOnButton.bezelStyle = .rounded
        turnOnButton.controlSize = .small
        turnOnButton.isEnabled = !busy

        let forgetButton = NSButton(title: "", target: self, action: #selector(forgetClicked))
        forgetButton.isBordered = false
        forgetButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Forget")
        forgetButton.isEnabled = !busy
        forgetButton.toolTip = "Forget this display without turning it on"

        var headerViews: [NSView] = [icon, nameLabel, spacer]
        if busy {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            headerViews.append(spinner)
        }
        headerViews.append(contentsOf: [turnOnButton, forgetButton])

        let topRow = NSStackView(views: headerViews)
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = 8

        let container = NSStackView(views: [topRow])
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 2
        container.translatesAutoresizingMaskIntoConstraints = false

        if let error = model.blackOut.errors[record.uuid] {
            let errorLabel = NSTextField(wrappingLabelWithString: error)
            errorLabel.font = .systemFont(ofSize: 12)
            errorLabel.textColor = .systemRed
            errorLabel.preferredMaxLayoutWidth = 388
            container.addArrangedSubview(errorLabel)
        }

        addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: topAnchor),
            container.leadingAnchor.constraint(equalTo: leadingAnchor),
            container.trailingAnchor.constraint(equalTo: trailingAnchor),
            container.bottomAnchor.constraint(equalTo: bottomAnchor),
            topRow.widthAnchor.constraint(equalTo: container.widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func turnOnClicked() {
        let record = self.record
        Task { await model.blackOut.turnOn(record) }
    }

    @objc private func forgetClicked() {
        model.blackOut.forget(record.uuid)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
