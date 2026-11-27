import AppKit

/// Pure AppKit card representing one online display inside the menu bar popover.
@MainActor
final class DisplayCardView: NSView, NSTextFieldDelegate {
    private let model: AppModel
    private let onLayoutChange: () -> Void
    private var display: DisplayInfo
    var identificationNumber: Int? {
        didSet { updateName() }
    }
    private func updateName() {
        nameLabel.stringValue = identificationNumber.map { "\($0) · \(display.name)" } ?? display.name
    }

    private var editingSize = false

    private let stack = NSStackView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let mainBadge = CapsuleBadgeView(title: "Main")
    private let nativeLabel = NSTextField(labelWithString: "")
    private let sizeButton = NSButton(title: "", target: nil, action: nil)
    private let trailingLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let powerSwitch = NSSwitch()

    private let customSizeRow = NSStackView()
    private let sizeField = NSTextField()
    private let saveSizeButton = NSButton(title: "Save", target: nil, action: nil)

    private let resetSizeButton = NSButton(title: "Restore Default Resolution", target: nil, action: nil)
    private let mirrorLabel = NSTextField(wrappingLabelWithString: "Mirroring another display. Change the size on that display.")
    private lazy var scaleSlider = ScaleSliderView { [weak self] mode in
        guard let self else { return }
        let currentDisplay = self.display
        Task { await self.model.preview(mode, uuid: currentDisplay.uuid) }
    }

    private let sharpnessRow = NSStackView()
    private let sharpnessIcon = NSImageView()
    private let sharpnessSubtitle = NSTextField(labelWithString: "")
    private let hiDPIButton = NSButton(title: "Enable…", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")

    private lazy var chevronImage: NSImage? = {
        let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
        return NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }()

    init(model: AppModel, display: DisplayInfo, onLayoutChange: @escaping () -> Void) {
        self.model = model
        self.display = display
        self.onLayoutChange = onLayoutChange
        super.init(frame: .zero)
        setupViews()
        update(display: display)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardAppearance()
    }

    func update(display: DisplayInfo) {
        self.display = display
        let busy = model.isBusy(display.uuid)
        let canTurnOff = model.blackOut.canTurnOff(display)

        updateName()
        mainBadge.isHidden = !display.isMain
        nativeLabel.isHidden = display.nativeWidth == 0 || display.nativeHeight == 0
        nativeLabel.stringValue = "\(display.nativeWidth)×\(display.nativeHeight) ·"
        sizeButton.title = display.diagonalInches.map(ScreenGeometry.label) ?? "Size"
        trailingLabel.stringValue = trailingDetails(for: display)
        trailingLabel.isHidden = trailingLabel.stringValue.isEmpty

        if busy {
            spinner.isHidden = false
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }

        powerSwitch.state = .on
        powerSwitch.isEnabled = !busy && model.blackOut.isSupported && canTurnOff
        if display.isBuiltIn {
            powerSwitch.toolTip = "Built-in displays can't be turned off"
        } else if canTurnOff {
            powerSwitch.toolTip = "Turn \(display.name) off (BlackOut)"
        } else {
            powerSwitch.toolTip = "The last visible display can't be turned off"
        }

        sizeButton.isEnabled = !busy
        resetSizeButton.isHidden = display.isMirrorTarget
        resetSizeButton.isEnabled = !busy && display.defaultMode != nil
        resetSizeButton.toolTip = display.hasModes && display.defaultMode == nil
            ? "macOS did not report a default mode for this display."
            : "Restore the macOS default resolution."
        customSizeRow.isHidden = !editingSize

        if display.isMirrorTarget {
            mirrorLabel.isHidden = false
            scaleSlider.isHidden = true
            sharpnessRow.isHidden = true
        } else {
            mirrorLabel.isHidden = true
            scaleSlider.isHidden = false
            sharpnessRow.isHidden = false
            scaleSlider.update(display: display, busy: busy)
            updateSharpnessRow(display: display, busy: busy)
        }

        if let error = model.error(for: display.uuid) {
            errorLabel.stringValue = error
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        applyCardAppearance()

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
        ])

        setupHeader()
        setupCustomSizeRow()

        mirrorLabel.font = .systemFont(ofSize: 12)
        mirrorLabel.textColor = .secondaryLabelColor
        mirrorLabel.preferredMaxLayoutWidth = 360
        stack.addArrangedSubview(mirrorLabel)

        stack.addArrangedSubview(scaleSlider)
        scaleSlider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        resetSizeButton.target = self
        resetSizeButton.action = #selector(resetDisplaySize)
        resetSizeButton.controlSize = .small
        stack.addArrangedSubview(resetSizeButton)

        setupSharpnessRow()

        errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 360
        errorLabel.isHidden = true
        stack.addArrangedSubview(errorLabel)
    }

    private func setupHeader() {
        let iconView = NSImageView()
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
        iconView.image = NSImage(systemSymbolName: "display", accessibilityDescription: nil)?.withSymbolConfiguration(iconConfig)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = NSStackView(views: [nameLabel, mainBadge])
        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 6

        nativeLabel.font = .systemFont(ofSize: 12)
        nativeLabel.textColor = .secondaryLabelColor

        sizeButton.isBordered = false
        sizeButton.font = .systemFont(ofSize: 12)
        sizeButton.contentTintColor = .secondaryLabelColor
        sizeButton.image = chevronImage
        sizeButton.imagePosition = .imageTrailing
        sizeButton.target = self
        sizeButton.action = #selector(openSizeMenu(_:))
        sizeButton.toolTip = "Screen size (diagonal). Change it if your monitor reports the wrong size; it sets PPI and the Recommended UI size."
        sizeButton.setContentHuggingPriority(.required, for: .horizontal)

        trailingLabel.font = .systemFont(ofSize: 12)
        trailingLabel.textColor = .secondaryLabelColor

        let subtitleRow = NSStackView(views: [nativeLabel, sizeButton, trailingLabel])
        subtitleRow.orientation = .horizontal
        subtitleRow.alignment = .centerY
        subtitleRow.spacing = 4

        let textStack = NSStackView(views: [titleRow, subtitleRow])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true

        powerSwitch.target = self
        powerSwitch.action = #selector(powerSwitchToggled(_:))
        powerSwitch.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [iconView, textStack, spacer, spinner, powerSwitch])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func setupCustomSizeRow() {
        let label = NSTextField(labelWithString: "Diagonal")
        label.font = .systemFont(ofSize: 13)

        sizeField.placeholderString = "27"
        sizeField.controlSize = .small
        sizeField.font = .systemFont(ofSize: 12)
        sizeField.delegate = self
        sizeField.translatesAutoresizingMaskIntoConstraints = false
        sizeField.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let unitLabel = NSTextField(labelWithString: "inches")
        unitLabel.font = .systemFont(ofSize: 13)
        unitLabel.textColor = .secondaryLabelColor

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelCustomSize))
        cancelButton.controlSize = .small
        cancelButton.bezelStyle = .rounded

        saveSizeButton.controlSize = .small
        saveSizeButton.bezelStyle = .rounded
        saveSizeButton.target = self
        saveSizeButton.action = #selector(saveCustomSize)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        customSizeRow.orientation = .horizontal
        customSizeRow.alignment = .centerY
        customSizeRow.spacing = 8
        customSizeRow.addArrangedSubview(label)
        customSizeRow.addArrangedSubview(sizeField)
        customSizeRow.addArrangedSubview(unitLabel)
        customSizeRow.addArrangedSubview(spacer)
        customSizeRow.addArrangedSubview(cancelButton)
        customSizeRow.addArrangedSubview(saveSizeButton)
        customSizeRow.isHidden = true
        customSizeRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(customSizeRow)
        customSizeRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func setupSharpnessRow() {
        sharpnessIcon.setContentHuggingPriority(.required, for: .horizontal)

        let title = NSTextField(labelWithString: "Flexible HiDPI")
        title.font = .systemFont(ofSize: 13, weight: .medium)

        sharpnessSubtitle.font = .systemFont(ofSize: 12)
        sharpnessSubtitle.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [title, sharpnessSubtitle])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        hiDPIButton.bezelStyle = .rounded
        hiDPIButton.target = self
        hiDPIButton.action = #selector(toggleHiDPI)
        hiDPIButton.toolTip = "Asks for your administrator password."
        hiDPIButton.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        sharpnessRow.orientation = .horizontal
        sharpnessRow.alignment = .centerY
        sharpnessRow.spacing = 10
        sharpnessRow.addArrangedSubview(sharpnessIcon)
        sharpnessRow.addArrangedSubview(textStack)
        sharpnessRow.addArrangedSubview(spacer)
        sharpnessRow.addArrangedSubview(hiDPIButton)
        sharpnessRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(sharpnessRow)
        sharpnessRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func updateSharpnessRow(display: DisplayInfo, busy: Bool) {
        let installed = model.hiDPI.isInstalled(display)
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        sharpnessIcon.image = NSImage(
            systemSymbolName: installed ? "checkmark.seal.fill" : "wand.and.stars",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(config)
        sharpnessIcon.contentTintColor = installed ? .systemGreen : .secondaryLabelColor
        sharpnessSubtitle.stringValue = installed
            ? "On · \(display.stops.count) sizes"
            : "+\(model.hiDPI.ladderCount(for: display)) sizes"
        hiDPIButton.title = installed ? "Disable…" : "Enable…"
        hiDPIButton.isEnabled = !busy && display.hasModes && (installed || model.hiDPI.ladderCount(for: display) > 0)
    }

    private func trailingDetails(for display: DisplayInfo) -> String {
        var parts: [String] = []
        if let ppi = display.pixelsPerInch { parts.append("\(ppi) PPI") }
        if let current = display.current, current.refreshRate > 0 { parts.append("\(Int(current.refreshRate.rounded())) Hz") }
        return parts.isEmpty ? "" : "· " + parts.joined(separator: " · ")
    }

    private func applyCardAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.18).cgColor
        }
    }

    @objc private func powerSwitchToggled(_ sender: NSSwitch) {
        guard sender.state == .off else { return }
        sender.state = .on
        guard !display.isBuiltIn else { return }
        let currentDisplay = display
        Task { await model.blackOut.turnOff(currentDisplay) }
    }

    @objc private func openSizeMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let detected = display.detectedDiagonalInches.map { " (\(ScreenGeometry.label($0)))" } ?? ""
        let autoItem = NSMenuItem(title: "Automatic\(detected)", action: #selector(pickAutomaticSize), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = display.hasCustomSize ? .off : .on
        menu.addItem(autoItem)
        menu.addItem(.separator())

        for inches in ScreenGeometry.presetDiagonals {
            let item = NSMenuItem(title: ScreenGeometry.label(inches), action: #selector(pickPresetSize(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = inches
            if display.hasCustomSize, let current = display.diagonalInches, abs(current - inches) < 0.05 {
                item.state = .on
            }
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let customItem = NSMenuItem(title: "Custom…", action: #selector(beginCustomSize), keyEquivalent: "")
        customItem.target = self
        menu.addItem(customItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    @objc private func pickAutomaticSize() {
        model.setScreenSize(nil, for: display)
    }

    @objc private func pickPresetSize(_ sender: NSMenuItem) {
        guard let inches = sender.representedObject as? Double else { return }
        model.setScreenSize(inches, for: display)
    }

    @objc private func beginCustomSize() {
        sizeField.stringValue = display.diagonalInches.map { String(format: "%.1f", $0) } ?? ""
        saveSizeButton.isEnabled = ScreenGeometry.parseDiagonal(sizeField.stringValue) != nil
        editingSize = true
        customSizeRow.isHidden = false
        onLayoutChange()
        window?.makeFirstResponder(sizeField)
    }

    @objc private func cancelCustomSize() {
        editingSize = false
        customSizeRow.isHidden = true
        onLayoutChange()
    }

    @objc private func saveCustomSize() {
        guard let inches = ScreenGeometry.parseDiagonal(sizeField.stringValue) else { return }
        model.setScreenSize(inches, for: display)
        editingSize = false
        customSizeRow.isHidden = true
        onLayoutChange()
    }

    @objc private func resetDisplaySize() {
        cancelCustomSize()
        scaleSlider.cancelPendingApply()
        let uuid = display.uuid
        Task { await model.resetDisplaySize(for: uuid) }
    }

    @objc private func toggleHiDPI() {
        let currentDisplay = display
        let installed = model.hiDPI.isInstalled(currentDisplay)
        Task {
            if installed {
                await model.hiDPI.remove(for: currentDisplay)
            } else {
                await model.hiDPI.install(for: currentDisplay)
            }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        saveSizeButton.isEnabled = ScreenGeometry.parseDiagonal(sizeField.stringValue) != nil
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            saveCustomSize()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelCustomSize()
            return true
        }
        return false
    }
}

@MainActor
private final class CapsuleBadgeView: NSView {
    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.35).cgColor
        }
    }
}
