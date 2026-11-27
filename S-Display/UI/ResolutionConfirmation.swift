import AppKit

/// Owned by the preview operation, so dismissing the menu never dismisses its timer.
@MainActor
final class ResolutionConfirmation: NSObject {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    private var answer: CheckedContinuation<Bool, Never>?
    private var timer: Task<Void, Never>?

    func ask(display: String, mode: RawMode) async -> Bool {
        panel.title = "Keep this resolution?"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let size = NSTextField(labelWithString: "\(display) · \(mode.width)×\(mode.height)")
        let countdown = NSTextField(labelWithString: "Restoring the previous resolution in 15 seconds.")
        let keep = NSButton(title: "Keep Resolution", target: self, action: #selector(accept))
        let revert = NSButton(title: "Revert", target: self, action: #selector(reject))
        revert.keyEquivalent = "\u{1b}"
        keep.keyEquivalent = "\r"
        let buttons = NSStackView(views: [revert, keep])
        let content = NSStackView(views: [size, countdown, buttons])
        content.orientation = .vertical
        content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        panel.center()
        return await withCheckedContinuation { continuation in
            answer = continuation
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            timer = Task {
                let deadline = ContinuousClock.now + .seconds(15)
                for remaining in (0..<15).reversed() {
                    do { try await Task.sleep(until: deadline - .seconds(remaining), clock: .continuous) }
                    catch { return }
                    countdown.stringValue = "Restoring the previous resolution in \(remaining) seconds."
                }
                finish(false)
            }
        }
    }

    @objc private func accept() { finish(true) }
    @objc private func reject() { finish(false) }

    private func finish(_ keep: Bool) {
        timer?.cancel()
        timer = nil
        panel.orderOut(nil)
        answer?.resume(returning: keep)
        answer = nil
    }
}
