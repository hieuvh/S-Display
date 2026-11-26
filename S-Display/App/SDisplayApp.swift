import AppKit
import Observation

/// Pure AppKit entry point: zero SwiftUI dependency in the binary, so no SwiftUI/AttributeGraph/Metal
/// overhead is ever loaded. The popover view controller is created lazily on click and released on close.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var model: AppModel?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private lazy var allOnImage = NSImage(systemSymbolName: "display.2", accessibilityDescription: "S-Display")
    private lazy var someOffImage = NSImage(systemSymbolName: "display", accessibilityDescription: "S-Display")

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
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseDown])
        }
        statusItem = item
        observeStatusIcon()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if let popover, popover.isShown {
            popover.close()
            return
        }
        guard let model, let button = statusItem?.button else { return }
        model.refreshLaunchAtLogin()
        model.registry.beginFullModes()

        let controller = MenuPanelViewController(model: model)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        self.popover = popover

        button.highlight(true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        controller.view.window?.makeKey()
    }

    /// Prevent transient dismissal from closing the popover right before the status button's
    /// own click handler fires (which would otherwise reopen it immediately).
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown || event.type == .rightMouseDown,
           event.window === statusItem?.button?.window {
            return false
        }
        return true
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem?.button?.highlight(false)
        popover?.contentViewController = nil
        popover = nil
        model?.registry.endFullModes()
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
