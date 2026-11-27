import AppKit
import Observation

/// Pure AppKit popover content controller replacing the SwiftUI menu panel to eliminate
/// SwiftUI/AttributeGraph/Metal memory overhead while keeping live reactive updates.
@MainActor
final class MenuPanelViewController: NSViewController {
    static let panelWidth: CGFloat = 420
    private static let maxScrollHeight: CGFloat = 500

    private let model: AppModel
    private var isObserving = false
    private var availableVisibleHeight: CGFloat?
    private var isUpdatingLayout = false
    var onPreferredSizeChange: ((NSSize) -> Void)?

    private let rootStack = NSStackView()
    private let unsupportedBanner = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "")

    private let scrollView = NSScrollView()
    private let scrollDocumentView = FlippedView()
    private let scrollContentStack = NSStackView()
    private var scrollHeightConstraint: NSLayoutConstraint?

    private var cardsByUUID: [String: DisplayCardView] = [:]
    private let turnedOffSection = TurnedOffSectionView()

    private let identification = DisplayIdentification()
    private let identifyButton = NSButton(title: "Identify", target: nil, action: nil)
    private let profilesButton = NSButton(title: "Profiles", target: nil, action: nil)
    private let recoveryMenuButton = NSButton(title: "Shortcut…", target: nil, action: nil)
    private let turnAllOnButton = NSButton(title: "Turn all displays on", target: nil, action: nil)
    private let turnAllOnAndQuit = NSButton(title: "Turn All On & Quit", target: nil, action: nil)
    private let quitButton = NSButton(title: "Quit", target: nil, action: nil)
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
        container.autoresizingMask = [.width, .height]
        view = container

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 12
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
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
        stopObserving()
    }

    func updateAvailableHeight(_ visibleHeight: CGFloat) {
        availableVisibleHeight = visibleHeight
        if isViewLoaded {
            updateLayoutSize()
        }
    }

    func stopObserving() {
        isObserving = false
        identification.clear()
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

        identifyButton.target = self
        identifyButton.action = #selector(identify)
        identifyButton.toolTip = "Show matching numbers on your displays"
        profilesButton.target = self
        profilesButton.action = #selector(openProfiles)
        let row = NSStackView(views: [title, spacer, identifyButton, profilesButton, refreshButton])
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
        let contentWidth = Self.panelWidth - 32
        scrollDocumentView.translatesAutoresizingMaskIntoConstraints = true
        scrollDocumentView.autoresizingMask = [.width]
        scrollDocumentView.frame = NSRect(x: 0, y: 0, width: contentWidth, height: 0)

        scrollContentStack.orientation = .vertical
        scrollContentStack.alignment = .leading
        scrollContentStack.spacing = 12
        scrollContentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollDocumentView.addSubview(scrollContentStack)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = scrollDocumentView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            scrollContentStack.topAnchor.constraint(equalTo: scrollDocumentView.topAnchor),
            scrollContentStack.leadingAnchor.constraint(equalTo: scrollDocumentView.leadingAnchor),
            scrollContentStack.trailingAnchor.constraint(equalTo: scrollDocumentView.trailingAnchor),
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

        turnAllOnButton.target = self
        turnAllOnButton.action = #selector(turnAllOnClicked)
        turnAllOnButton.bezelStyle = .rounded
        turnAllOnButton.setAccessibilityLabel("Turn all displays on")
        recoveryMenuButton.target = self
        recoveryMenuButton.action = #selector(openShortcuts)
        let recoveryRow = NSStackView(views: [turnAllOnButton, recoveryMenuButton])
        footer.addArrangedSubview(recoveryRow)
        recoveryRow.widthAnchor.constraint(equalTo: footer.widthAnchor).isActive = true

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

        turnAllOnAndQuit.target = self
        turnAllOnAndQuit.action = #selector(turnAllOnAndQuitClicked)
        turnAllOnAndQuit.bezelStyle = .rounded

        quitButton.target = self
        quitButton.action = #selector(quitClicked)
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
        let shortcut = model.recoveryShortcut.map { AppModel.recoveryLabels[$0] }
        turnAllOnButton.title = ["Turn all displays on", shortcut].compactMap { $0 }.joined(separator: "  ")
        turnAllOnButton.setAccessibilityHelp(shortcut.map { "Shortcut: \($0)" })
        turnAllOnButton.toolTip = model.pointerShortcutAvailable ? "⌃⌥⌘B turns off the display under the pointer." : nil
        identifyButton.isEnabled = !viewableDisplays.isEmpty
        profilesButton.isEnabled = hasLoaded && !model.operationsInProgress
        quitButton.title = offRecords.isEmpty ? "Quit" : "Quit & Leave Displays Off"
        quitButton.isEnabled = !model.operationsInProgress
        turnAllOnAndQuit.isHidden = offRecords.isEmpty
        turnAllOnAndQuit.isEnabled = !model.operationsInProgress
        let pointerError = model.pointerShortcutAvailable ? nil : "The turn-off shortcut ⌃⌥⌘B is unavailable."
        let footerErrors = [model.shortcutError, pointerError, model.launchAtLoginError, model.quitError,
                            model.profileService.error, model.profileService.applying.map { "Applying \($0)…" }].compactMap { $0 }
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

            card.identificationNumber = identification.numbers[display.uuid]
            let arranged = scrollContentStack.arrangedSubviews
            if card.superview !== scrollContentStack {
                scrollContentStack.insertArrangedSubview(card, at: min(index, arranged.count))
                card.widthAnchor.constraint(equalTo: scrollContentStack.widthAnchor).isActive = true
            } else if index >= arranged.count || arranged[index] !== card {
                scrollContentStack.removeArrangedSubview(card)
                scrollContentStack.insertArrangedSubview(card, at: min(index, scrollContentStack.arrangedSubviews.count))
            }
        }
    }

    private func updateLayoutSize() {
        guard !isUpdatingLayout else { return }
        isUpdatingLayout = true
        defer { isUpdatingLayout = false }

        if abs(view.frame.width - Self.panelWidth) > 0.5 {
            view.frame.size.width = Self.panelWidth
        }

        scrollHeightConstraint?.constant = 0
        rootStack.layoutSubtreeIfNeeded()
        let chromeHeight = (rootStack.fittingSize.height + 32).rounded(.up)

        let visibleHeight = availableVisibleHeight
            ?? view.window?.screen?.visibleFrame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 900
        let maxScroll = MenuPanelGeometry.maxScrollHeight(
            visibleHeight: visibleHeight,
            chromeHeight: chromeHeight,
            cap: Self.maxScrollHeight
        )

        if !scrollView.isHidden {
            let contentWidth = Self.panelWidth - 32
            if abs(scrollDocumentView.frame.width - contentWidth) > 0.5 {
                scrollDocumentView.frame.size.width = contentWidth
            }
            scrollDocumentView.layoutSubtreeIfNeeded()
            let contentHeight = scrollContentStack.fittingSize.height.rounded(.up)
            let docRect = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)
            if scrollDocumentView.frame != docRect {
                scrollDocumentView.frame = docRect
            }
            let targetScrollHeight = min(contentHeight, maxScroll)
            scrollHeightConstraint?.constant = targetScrollHeight
            scrollView.hasVerticalScroller = contentHeight > targetScrollHeight + 0.5

            let maxOffset = max(0, contentHeight - targetScrollHeight)
            let currentOrigin = scrollView.contentView.bounds.origin
            let clampedY = min(max(0, currentOrigin.y), maxOffset)
            if abs(clampedY - currentOrigin.y) > 0.5 {
                scrollView.contentView.scroll(to: NSPoint(x: currentOrigin.x, y: clampedY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        } else {
            scrollHeightConstraint?.constant = 0
            scrollView.hasVerticalScroller = false
        }

        let targetHeight = max((chromeHeight + (scrollHeightConstraint?.constant ?? 0)).rounded(.up), 80)
        let target = NSSize(width: Self.panelWidth, height: targetHeight)
        if preferredContentSize != target {
            preferredContentSize = target
            onPreferredSizeChange?(target)
        }
        rootStack.layoutSubtreeIfNeeded()
    }

    @objc private func identify() {
        identification.show(model.registry.displays.filter(\.isViewable)) { [weak self] in
            self?.cardsByUUID.values.forEach { $0.identificationNumber = nil }
        }
        for (uuid, card) in cardsByUUID { card.identificationNumber = identification.numbers[uuid] }
    }

    @objc private func openShortcuts() {
        let menu = NSMenu()
        for (index, label) in AppModel.recoveryLabels.enumerated() {
            let item = menu.addItem(withTitle: label, action: #selector(selectShortcut(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = model.recoveryShortcut == index ? .on : .off
        }
        menu.popUp(positioning: nil, at: .zero, in: recoveryMenuButton)
    }

    @objc private func selectShortcut(_ item: NSMenuItem) {
        model.setRecoveryShortcut(item.tag)
    }

    @objc private func openProfiles() {
        let menu = NSMenu()
        let delete = NSMenu()
        for profile in model.profileService.profiles {
            for (list, action) in [(menu, #selector(applyProfile(_:))), (delete, #selector(removeProfile(_:)))] {
                let item = list.addItem(withTitle: profile.name, action: action, keyEquivalent: "")
                item.representedObject = profile.id
                item.target = self
            }
        }
        if !delete.items.isEmpty {
            menu.addItem(.separator())
            menu.addItem(withTitle: "Delete Profile", action: nil, keyEquivalent: "").submenu = delete
        }
        menu.addItem(withTitle: "Save Current Setup…", action: #selector(saveProfile), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: .zero, in: profilesButton)
    }

    @objc private func saveProfile() {
        let prompt = NSAlert()
        prompt.messageText = "Save current display setup"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Profile name"
        prompt.accessoryView = field
        prompt.addButton(withTitle: "Save")
        prompt.addButton(withTitle: "Cancel")
        prompt.window.initialFirstResponder = field
        NSApp.activate()
        guard prompt.runModal() == .alertFirstButtonReturn, !model.operationsInProgress else { return }
        model.profileService.save(name: field.stringValue)
    }

    @objc private func applyProfile(_ item: NSMenuItem) {
        guard !model.operationsInProgress, let id = item.representedObject as? UUID,
              let profile = model.profileService.profiles.first(where: { $0.id == id }) else { return }
        model.profileService.apply(profile)
    }

    @objc private func removeProfile(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        model.profileService.remove(id)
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
        Task { await model.turnAllOn() }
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

        let busy = model.isBusy(record.uuid)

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

        let forgetButton = NSButton(title: "", target: self, action: #selector(openActions(_:)))
        forgetButton.isBordered = false
        forgetButton.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "More actions")
        forgetButton.isEnabled = !busy
        forgetButton.toolTip = "More actions for \(record.name)"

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

    @objc private func openActions(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Forget This Display", action: #selector(forgetClicked), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: .zero, in: sender)
    }

    @objc private func forgetClicked() {
        model.blackOut.forget(record.uuid)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
