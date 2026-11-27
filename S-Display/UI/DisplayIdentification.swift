import AppKit

@MainActor
final class DisplayIdentification {
    private var panels: [NSPanel] = []
    private var timer: Task<Void, Never>?
    private(set) var numbers: [String: Int] = [:]

    func show(_ displays: [DisplayInfo], didFinish: @escaping @MainActor () -> Void) {
        clear()
        var screenNumbers: [CGDirectDisplayID: Int] = [:]
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  displays.contains(where: { $0.id == id.uint32Value }) else { continue }
            let number = panels.count + 1
            screenNumbers[id.uint32Value] = number
            let frame = NSRect(x: screen.frame.midX - 60, y: screen.frame.midY - 45, width: 120, height: 90)
            let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .statusBar
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let label = NSTextField(labelWithString: String(number))
            label.font = .boldSystemFont(ofSize: 60)
            label.alignment = .center
            let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
            label.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            ])
            panel.contentView = content
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        for display in displays {
            numbers[display.uuid] = screenNumbers[display.id] ?? screenNumbers[display.mirrorsDisplay]
        }
        timer = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            clear()
            didFinish()
        }
    }

    func clear() {
        timer?.cancel()
        timer = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        numbers.removeAll()
    }
}
