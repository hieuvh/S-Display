import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement

@MainActor
@Observable
final class AppModel {
    let registry = DisplayRegistry()
    let blackOut: BlackOutService
    let resolution: ResolutionService
    let hiDPI: HiDPIOverrideService

    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var launchAtLoginError: String?
    private(set) var quitError: String?
    @ObservationIgnored private var isQuitting = false

    init() {
        blackOut = BlackOutService(registry: registry)
        resolution = ResolutionService(registry: registry)
        hiDPI = HiDPIOverrideService(registry: registry, blackOut: blackOut, resolution: resolution)
        registry.onChange = { [weak self] in self?.displaysChanged() }
        registry.start()
        blackOut.start()
        registerHotkeys()
        #if DEBUG
        DebugCommands.install(on: self)
        #endif
    }

    func isBusy(_ uuid: String) -> Bool {
        blackOut.busy.contains(uuid) || resolution.busy.contains(uuid) || hiDPI.busy.contains(uuid)
    }

    func error(for uuid: String) -> String? {
        hiDPI.errors[uuid] ?? resolution.errors[uuid] ?? blackOut.errors[uuid]
    }

    /// Overrides the display's diagonal (nil = use EDID). Drives PPI and the Recommended size.
    func setScreenSize(_ inches: Double?, for display: DisplayInfo) {
        var overrides = Preferences.screenSizeOverrides
        overrides[display.uuid] = inches
        Preferences.screenSizeOverrides = overrides
        registry.refresh()
    }

    func resetDisplaySize(for uuid: String) async {
        guard !isBusy(uuid), let display = registry.display(uuid: uuid), !display.isMirrorTarget,
              let mode = display.defaultMode else { return }
        if await resolution.apply(mode, to: display) {
            setScreenSize(nil, for: display)
        }
    }

    func refreshLaunchAtLogin() {
        let enabled = SMAppService.mainApp.status == .enabled
        if launchAtLogin != enabled {
            launchAtLogin = enabled
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Launch at login: \(error.localizedDescription)"
        }
        refreshLaunchAtLogin()
    }

    func turnOffDisplayUnderPointer() {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = registry.displays.first(where: { $0.id == number.uint32Value }),
              !isBusy(display.uuid),
              blackOut.canTurnOff(display)
        else {
            NSSound.beep()
            return
        }
        Task { await blackOut.turnOff(display) }
    }

    /// Plain Quit leaves turned-off displays off (they come back with a replug, a restart or S-Display).
    func quit(turningDisplaysOn: Bool) {
        guard !isQuitting else { return }
        isQuitting = true
        quitError = nil
        Task {
            if turningDisplaysOn, !(await blackOut.turnAllOn()) {
                quitError = "Some displays could not be confirmed on. Check their connections and retry, or choose Quit."
                isQuitting = false
                return
            }
            NSApp.terminate(nil)
        }
    }

    private func displaysChanged() {
        blackOut.displaysChanged()
        hiDPI.refresh(registry.displays)
    }

    private func registerHotkeys() {
        let modifiers = controlKey | optionKey | cmdKey
        HotkeyService.shared.register(keyCode: kVK_ANSI_0, modifiers: modifiers) { [weak self] in
            guard let self else { return }
            Task { await self.blackOut.turnAllOn() }
        }
        HotkeyService.shared.register(keyCode: kVK_ANSI_B, modifiers: modifiers) { [weak self] in
            self?.turnOffDisplayUnderPointer()
        }
    }
}
