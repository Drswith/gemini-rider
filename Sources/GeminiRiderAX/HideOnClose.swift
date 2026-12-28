import AppKit

@MainActor
public final class HideOnClose {
    private var tap: CFMachPort?
    private var pid: pid_t?

    public static func run() throws {
        guard geminiTrusted() else { throw AXFailure.permissionDenied }
        let listener = HideOnClose()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification] {
            center.addObserver(listener, selector: #selector(listener.update(_:)), name: name, object: nil)
        }
        defer { center.removeObserver(listener) }
        try listener.attach(GeminiUI.pid)
        withExtendedLifetime(listener) { CFRunLoopRun() }
    }

    @objc private func update(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == GeminiUI.bundle else { return }
        if note.name == NSWorkspace.didTerminateApplicationNotification {
            if app.processIdentifier == pid { try? attach(nil) }
        } else {
            do { try attach(app.processIdentifier) }
            catch { FileHandle.standardError.write(Data("Cannot attach Gemini shortcut listener\n".utf8)) }
        }
    }

    private func attach(_ target: pid_t?) throws {
        if target == pid, let tap, CFMachPortIsValid(tap) { return }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        pid = nil
        guard let target else { return }
        guard let port = CGEvent.tapCreateForPid(pid: target, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<HideOnClose>.fromOpaque(context).takeUnretainedValue()
                let handled = MainActor.assumeIsolated { owner.handle(type, event) }
                return handled ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { throw AXFailure.permissionDenied }
        tap = port
        pid = target
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    nonisolated static func matches(_ event: CGEvent) -> Bool {
        let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        guard event.flags.intersection(modifiers) == .maskCommand,
              event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return false }
        return NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.lowercased() == "w"
    }

    nonisolated static func isLastWindow(_ windows: [AXUIElement], focused: AXUIElement) -> Bool {
        windows.count == 1 && CFEqual(windows[0], focused)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == .keyDown, Self.matches(event), let pid,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let app = Node(element: AXUIElementCreateApplication(pid))
        AXUIElementSetMessagingTimeout(app.element, 0.04)
        guard let windows = app.attr("AXWindows") as? [AXUIElement],
              let focused = app.node("AXFocusedWindow"), Self.isLastWindow(windows, focused: focused.element),
              let main = app.node("AXMainWindow"), CFEqual(main.element, focused.element) else { return false }
        AXUIElementSetMessagingTimeout(focused.element, 0.04)
        guard focused.string("AXSubrole") == "AXStandardWindow",
              focused.attr("AXModal") as? Bool == false,
              focused.attr("AXMinimized") as? Bool == false else { return false }
        return AXUIElementSetAttributeValue(app.element, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
    }
}
