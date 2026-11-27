import AppKit
import Observation

/// Pure AppKit entry point: zero SwiftUI dependency in the binary, so no SwiftUI/AttributeGraph/Metal
/// overhead is ever loaded. The floating menu panel and its view controller are created lazily on click
/// and released on close.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel?
    private var statusItem: NSStatusItem?
    private var panel: MenuPanel?
    private var panelController: MenuPanelViewController?
    private var hasFullModeLease = false
    private var lastAutoDismissTime: ContinuousClock.Instant?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var notificationObservers: [NSObjectProtocol] = []
    private var repositionTask: Task<Void, Never>?
    private lazy var allOnImage = NSImage(systemSymbolName: "display.2", accessibilityDescription: "S-Display")
    private lazy var someOffImage = NSImage(systemSymbolName: "display", accessibilityDescription: "S-Display")

    private var isPanelOpen: Bool { panel?.isVisible == true }

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = AppModel()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseDown])
        }
        statusItem = item
        observeStatusIcon()
        installLifecycleObservers()
    }

    private func installLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        notificationObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closePanel(autoDismissed: false) }
            }
        )

        let defaultCenter = NotificationCenter.default
        notificationObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleScreenParametersChanged() }
            }
        )
        notificationObservers.append(
            defaultCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.closePanel(autoDismissed: true) }
            }
        )
    }

    @objc private func togglePanel(_ sender: AnyObject?) {
        if isPanelOpen {
            closePanel(autoDismissed: false)
            return
        }
        if let dismissedAt = lastAutoDismissTime, ContinuousClock.now - dismissedAt < .milliseconds(180) {
            lastAutoDismissTime = nil
            return
        }
        openPanel()
    }

    private func openPanel() {
        guard let model, statusItem?.button != nil else { return }
        if panel != nil || panelController != nil {
            closePanel(autoDismissed: false)
        }

        model.refreshLaunchAtLogin()
        if !hasFullModeLease {
            model.registry.beginFullModes()
            hasFullModeLease = true
        }

        guard let (anchor, visibleFrame, screenFrame) = resolveAnchorAndScreen() else {
            if hasFullModeLease {
                hasFullModeLease = false
                model.registry.endFullModes()
            }
            return
        }

        let controller = MenuPanelViewController(model: model)
        controller.updateAvailableHeight(visibleFrame.height)
        controller.onPreferredSizeChange = { [weak self] size in
            self?.repositionPanel(size: size)
        }

        let menuPanel = MenuPanel()
        menuPanel.delegate = self
        menuPanel.onEscape = { [weak self] in
            self?.closePanel(autoDismissed: false)
        }

        let backdrop = MenuPanelBackdropView(frame: NSRect(x: 0, y: 0, width: MenuPanelViewController.panelWidth, height: 200))
        backdrop.autoresizingMask = [.width, .height]

        let contentView = controller.view
        contentView.frame = backdrop.bounds
        contentView.autoresizingMask = [.width, .height]
        backdrop.addSubview(contentView)
        menuPanel.contentView = backdrop

        let initialFrame = MenuPanelGeometry.frame(
            anchor: anchor,
            panelSize: controller.preferredContentSize,
            visibleFrame: visibleFrame,
            screenFrame: screenFrame
        )
        menuPanel.setFrame(initialFrame, display: true)

        self.panel = menuPanel
        self.panelController = controller

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePanel(autoDismissed: true)
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown]) { [weak self] event in
            let eventWindowNumber = event.windowNumber
            let consumed = MainActor.assumeIsolated {
                guard let self, let buttonWindow = self.statusItem?.button?.window,
                      eventWindowNumber == buttonWindow.windowNumber else { return false }
                self.closePanel(autoDismissed: false)
                return true
            }
            return consumed ? nil : event
        }

        statusItem?.button?.highlight(true)
        NSApp.activate()
        menuPanel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.button?.highlight(self?.isPanelOpen == true)
        }
    }

    private func closePanel(autoDismissed: Bool) {
        guard panel != nil || panelController != nil || hasFullModeLease || globalMouseMonitor != nil || localMouseMonitor != nil else {
            return
        }
        repositionTask?.cancel()
        repositionTask = nil

        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }

        lastAutoDismissTime = autoDismissed ? .now : nil

        panelController?.onPreferredSizeChange = nil
        panelController?.stopObserving()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        panelController = nil

        if hasFullModeLease {
            hasFullModeLease = false
            model?.registry.endFullModes()
        }
        statusItem?.button?.highlight(false)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        closePanel(autoDismissed: true)
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        repositionPanelIfOpen()
    }

    private func handleScreenParametersChanged() {
        guard isPanelOpen else { return }
        repositionPanelIfOpen()
        repositionTask?.cancel()
        repositionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.repositionPanelIfOpen()
        }
    }

    private func repositionPanelIfOpen() {
        guard isPanelOpen, let controller = panelController, let (_, visibleFrame, _) = resolveAnchorAndScreen() else { return }
        controller.updateAvailableHeight(visibleFrame.height)
        repositionPanel(size: controller.preferredContentSize)
    }

    private func repositionPanel(size: NSSize) {
        guard let panel, let (anchor, visibleFrame, screenFrame) = resolveAnchorAndScreen() else { return }
        let target = MenuPanelGeometry.frame(
            anchor: anchor,
            panelSize: size,
            visibleFrame: visibleFrame,
            screenFrame: screenFrame
        )
        if panel.frame != target {
            panel.setFrame(target, display: true)
        }
    }

    private func resolveAnchorAndScreen() -> (anchor: CGRect?, visibleFrame: CGRect, screenFrame: CGRect)? {
        let anchor: CGRect? = if let button = statusItem?.button, let buttonWindow = button.window {
            buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            nil
        }
        let screen = statusItem?.button?.window?.screen
            ?? anchor.flatMap { rect in NSScreen.screens.first(where: { $0.frame.intersects(rect) }) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen else { return nil }
        return (anchor, screen.visibleFrame, screen.frame)
    }

    private func observeStatusIcon() {
        guard let model else { return }
        let isAllOn = withObservationTracking {
            model.blackOut.offRecords.isEmpty
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeStatusIcon()
            }
        }
        // A single screen in the menu bar while S-Display has a display turned off.
        statusItem?.button?.image = isAllOn ? allOnImage : someOffImage
    }
}

@MainActor
private final class MenuPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

@MainActor
private final class MenuPanelBackdropView: NSVisualEffectView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        applyBorderColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorderColor()
    }

    private func applyBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        }
    }
}
