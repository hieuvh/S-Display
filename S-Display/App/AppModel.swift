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

    let profileService: ProfileService
    private(set) var previewing = false
    private(set) var restoringDisplays = false
    private(set) var recoveryShortcut: Int?
    private(set) var shortcutError: String?
    private(set) var pointerShortcutAvailable = false

    static let recoveryKeys = [kVK_ANSI_0, kVK_ANSI_9, kVK_ANSI_8]
    static let recoveryLabels = ["⌃⌥⌘0", "⌃⌥⌘9", "⌃⌥⌘8"]

    var controlsLocked: Bool { previewing || profileService.applying != nil || restoringDisplays || isQuitting }
    var operationsInProgress: Bool {
        controlsLocked || !blackOut.busy.isEmpty || !resolution.busy.isEmpty || !hiDPI.busy.isEmpty
    }

    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var launchAtLoginError: String?
    private(set) var quitError: String?
    private var isQuitting = false

    init() {
        blackOut = BlackOutService(registry: registry)
        resolution = ResolutionService(registry: registry)
        hiDPI = HiDPIOverrideService(registry: registry, blackOut: blackOut, resolution: resolution)
        profileService = ProfileService(registry: registry, blackOut: blackOut, resolution: resolution)
        registry.onChange = { [weak self] in self?.displaysChanged() }
        registry.start()
        blackOut.start()
        registerHotkeys()
        #if DEBUG
        DebugCommands.install(on: self)
        #endif
    }

    func isBusy(_ uuid: String) -> Bool {
        controlsLocked || blackOut.busy.contains(uuid) || resolution.busy.contains(uuid) || hiDPI.busy.contains(uuid)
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
        await preview(mode, uuid: uuid)
    }

    func preview(_ mode: RawMode, uuid: String) async {
        guard !operationsInProgress, let display = registry.display(uuid: uuid) else { return }
        previewing = true
        defer { previewing = false }
        await resolution.preview(mode, on: display)
    }

    func turnAllOn() async {
        guard !restoringDisplays else { return }
        restoringDisplays = true
        defer { restoringDisplays = false }
        await profileService.cancelAndWait()
        await blackOut.turnAllOn()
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
        guard !operationsInProgress else { return }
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
        let index = UserDefaults.standard.integer(forKey: "recoveryShortcutIndex")
        setRecoveryShortcut(Self.recoveryKeys.indices.contains(index) ? index : 0)
        pointerShortcutAvailable = HotkeyService.shared.register(id: 2, keyCode: kVK_ANSI_B, modifiers: modifiers) { [weak self] in
            self?.turnOffDisplayUnderPointer()
        }
    }

    func setRecoveryShortcut(_ index: Int) {
        guard Self.recoveryKeys.indices.contains(index) else { return }
        if recoveryShortcut == index { shortcutError = nil; return }
        let registered = HotkeyService.shared.register(id: 1, keyCode: Self.recoveryKeys[index],
                                                       modifiers: controlKey | optionKey | cmdKey) { [weak self] in
            Task { await self?.turnAllOn() }
        }
        guard registered else {
            shortcutError = "\(Self.recoveryLabels[index]) is unavailable. Choose another recovery shortcut."
            return
        }
        shortcutError = nil
        recoveryShortcut = index
        UserDefaults.standard.set(index, forKey: "recoveryShortcutIndex")
    }
}
