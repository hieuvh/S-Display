import AppKit

/// Pure AppKit UI-size slider over a display's HiDPI stops. Applies only when the knob is released
/// (after a short debounce), since every mode switch makes the display blink.
@MainActor
final class ScaleSliderView: NSView {
    private let onApply: (ModeStop) -> Void

    private var display: DisplayInfo?
    private var stops: [ModeStop] = []
    private var index = 0
    private var isEditing = false
    private var pendingApply: Task<Void, Never>?

    private let stack = NSStackView()
    private let readoutLabel = NSTextField(labelWithString: "")
    private let slider = NSSlider()
    private let labelsRow = NSStackView()
    private let singleSizeButton = NSButton(title: "", target: nil, action: nil)
    private let recommendedButton = NSButton(title: "Recommended", target: nil, action: nil)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let warningLabel = NSTextField(wrappingLabelWithString: "")

    init(onApply: @escaping (ModeStop) -> Void) {
        self.onApply = onApply
        super.init(frame: .zero)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func update(display: DisplayInfo, busy: Bool) {
        let previousCurrent = self.display?.current
        let previousStops = self.stops

        self.display = display
        self.stops = display.stops

        // An unsuccessful switch leaves the mode unchanged. Once idle, show the actual selection.
        if (!busy && pendingApply == nil) || previousCurrent != display.current || previousStops != display.stops {
            syncFromDisplay()
        } else if !stops.isEmpty {
            index = min(max(index, 0), stops.count - 1)
        } else {
            index = 0
        }

        let hasSlider = display.hasModes && stops.count >= 2
        let hasSingleSize = display.hasModes && stops.count == 1
        slider.isHidden = !hasSlider
        labelsRow.isHidden = !hasSlider
        singleSizeButton.isHidden = !hasSingleSize
        emptyLabel.isHidden = hasSlider || hasSingleSize

        if hasSlider {
            slider.minValue = 0
            slider.maxValue = Double(stops.count - 1)
            if !isEditing {
                slider.doubleValue = Double(index)
            }
            slider.isEnabled = !busy

            let showRecommended = display.recommendedStopIndex != nil
                && display.recommendedStopIndex != display.currentStopIndex
            recommendedButton.isHidden = !showRecommended
            recommendedButton.isEnabled = !busy
        } else if !display.hasModes {
            emptyLabel.stringValue = "Loading HiDPI sizes…"
        } else if hasSingleSize, let stop = stops.first {
            let size = "\(stop.width)×\(stop.height) HiDPI"
            singleSizeButton.title = display.currentStopIndex == nil ? "Use \(size)" : "\(size) in use"
            singleSizeButton.isEnabled = !busy && display.currentStopIndex == nil
        } else {
            emptyLabel.stringValue = "No HiDPI sizes yet. Enable Flexible HiDPI below."
        }

        if !stops.isEmpty, let current = display.current, current.is1x {
            warningLabel.stringValue = "Now \(current.width)×\(current.height) at 1x (not HiDPI). Pick a size to make text sharper."
            warningLabel.isHidden = false
        } else {
            warningLabel.isHidden = true
        }

        updateReadout()
    }

    private func setupViews() {
        translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let titleLabel = NSTextField(labelWithString: "UI size")
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)

        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        readoutLabel.textColor = .secondaryLabelColor
        readoutLabel.alignment = .right

        let headerRow = NSStackView(views: [titleLabel, makeSpacer(), readoutLabel])
        headerRow.orientation = .horizontal
        headerRow.alignment = .firstBaseline
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(slider)
        slider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let largerLabel = NSTextField(labelWithString: "Larger text")
        largerLabel.font = .systemFont(ofSize: 12)
        largerLabel.textColor = .secondaryLabelColor

        let moreSpaceLabel = NSTextField(labelWithString: "More space")
        moreSpaceLabel.font = .systemFont(ofSize: 12)
        moreSpaceLabel.textColor = .secondaryLabelColor

        recommendedButton.isBordered = false
        recommendedButton.target = self
        recommendedButton.action = #selector(recommendedClicked)
        recommendedButton.attributedTitle = NSAttributedString(
            string: "Recommended",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: NSColor.controlAccentColor,
            ]
        )
        recommendedButton.toolTip = "About 110 points per inch, what macOS aims for on external displays"

        labelsRow.orientation = .horizontal
        labelsRow.alignment = .centerY
        labelsRow.distribution = .fill
        labelsRow.addArrangedSubview(largerLabel)
        labelsRow.addArrangedSubview(makeSpacer())
        labelsRow.addArrangedSubview(recommendedButton)
        labelsRow.addArrangedSubview(makeSpacer())
        labelsRow.addArrangedSubview(moreSpaceLabel)
        labelsRow.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(labelsRow)
        labelsRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        singleSizeButton.target = self
        singleSizeButton.action = #selector(applySingleSize)
        stack.addArrangedSubview(singleSizeButton)

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.preferredMaxLayoutWidth = 360
        stack.addArrangedSubview(emptyLabel)

        warningLabel.font = .systemFont(ofSize: 12)
        warningLabel.textColor = .systemOrange
        warningLabel.preferredMaxLayoutWidth = 360
        warningLabel.isHidden = true
        stack.addArrangedSubview(warningLabel)
    }

    private var selectedStop: ModeStop? {
        guard !stops.isEmpty else { return nil }
        return stops[min(max(index, 0), stops.count - 1)]
    }

    private func updateReadout() {
        if let display, !isEditing, display.currentStopIndex == nil, let current = display.current {
            readoutLabel.stringValue = "\(current.width)×\(current.height) · current"
            return
        }
        guard let display, let stop = selectedStop, display.nativeWidth > 0 else {
            readoutLabel.stringValue = ""
            return
        }
        let text = ModeLadder.textScalePercent(of: stop, nativeWidth: display.nativeWidth)
        readoutLabel.stringValue = "\(stop.width)×\(stop.height) · text \(text)%"
    }

    private func syncFromDisplay() {
        guard !isEditing else { return }
        guard let display, !stops.isEmpty else {
            index = 0
            return
        }
        if let current = display.currentStopIndex {
            index = current
        } else if let current = display.current {
            // Not on a HiDPI stop (e.g. native 1x): park the knob on the closest size without applying it.
            let nearest = stops.indices.min { abs(stops[$0].width - current.width) < abs(stops[$1].width - current.width) }
            index = nearest ?? 0
        } else {
            index = min(max(index, 0), stops.count - 1)
        }
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard !stops.isEmpty else { return }
        let rounded = min(max(Int(sender.doubleValue.rounded()), 0), stops.count - 1)
        index = rounded
        sender.doubleValue = Double(rounded)

        let eventType = NSApp.currentEvent?.type
        if eventType == .leftMouseDown || eventType == .leftMouseDragged {
            isEditing = true
            pendingApply?.cancel()
        } else {
            isEditing = false
            scheduleApply()
        }
        updateReadout()
    }

    @objc private func recommendedClicked() {
        guard let recommended = display?.recommendedStopIndex, stops.indices.contains(recommended) else { return }
        cancelPendingApply()
        index = recommended
        slider.doubleValue = Double(recommended)
        updateReadout()
        onApply(stops[recommended])
    }

    @objc private func applySingleSize() {
        guard stops.count == 1, let stop = stops.first else { return }
        cancelPendingApply()
        onApply(stop)
    }

    func cancelPendingApply() {
        pendingApply?.cancel()
        pendingApply = nil
        isEditing = false
    }

    private func scheduleApply() {
        cancelPendingApply()
        guard let stop = selectedStop else { return }
        let alreadyThere = display?.currentStopIndex.map { stops[$0] == stop } ?? false
        guard !alreadyThere else { return }
        pendingApply = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            self.pendingApply = nil
            self.onApply(stop)
        }
    }

    private func makeSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return spacer
    }
}
