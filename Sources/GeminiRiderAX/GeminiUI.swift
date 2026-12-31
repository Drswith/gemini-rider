import AppKit
import ApplicationServices

public enum UIError: String, Error {
    case windowTimeout = "window_timeout"
    case appClosed, draft, modelRestoreFailed, notReady, noWindow, noComposer, pressFailed, mountMismatch, busy, missingConversation, accountChanged, cannotSend
}

public struct ModelUnavailable: Error {
    public let options: [String]
}

struct Composer {
    let value: String?
    let chips: [String]
    let removable: Bool
    let busy: Bool

    func validate(mount: String? = nil) throws {
        guard let value else { throw UIError.noComposer }
        guard value.isEmpty else { throw UIError.draft }
        if let mount {
            guard removable, chips.contains(mount) else { throw UIError.mountMismatch }
            if busy { throw UIError.busy }
        }
    }

    static func delivery(cleared: Bool, running: Bool) -> Delivery {
        cleared || running ? .sent : .maybeSent
    }
}

public struct LockedDraft: Error {
    public let lock: ScreenLockSleepSnapshot
    public let conversation: String
}

public enum Delivery: Sendable { case sent, maybeSent }

private struct Node {
    let element: AXUIElement
    func attr(_ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return value
    }
    func string(_ key: String) -> String { attr(key) as? String ?? "" }
    func node(_ key: String) -> Node? {
        guard let ref = attr(key), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return Node(element: ref as! AXUIElement)
    }
    var minimizedWindow: Node? {
        guard let windows = attr("AXWindows") as? [AXUIElement], windows.count == 1 else { return nil }
        let window = Node(element: windows[0])
        guard window.role == "AXWindow", window.string("AXSubrole") == "AXStandardWindow",
              window.attr("AXMinimized") as? Bool == true,
              window.attr("AXModal") as? Bool == false else { return nil }
        return window
    }
    var role: String { string("AXRole") }
    var id: String { string("AXIdentifier") }
    var label: String { string("AXDescription") }
    var help: String { string("AXHelp") }
    var children: [Node] { (attr("AXChildren") as? [AXUIElement] ?? []).map(Node.init) }
    func find(_ depth: Int = 15, _ predicate: (Node) -> Bool) -> Node? {
        if predicate(self) { return self }
        if depth > 0 {
            for child in children {
                if let found = child.find(depth - 1, predicate) { return found }
            }
        }
        return nil
    }
    func all(_ depth: Int, _ predicate: (Node) -> Bool) -> [Node] {
        if predicate(self) { return [self] }
        return depth > 0 ? children.flatMap { $0.all(depth - 1, predicate) } : []
    }
    func press() throws {
        try ScreenLockSleepSnapshot.checkBeforeAction()
        guard AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { throw UIError.pressFailed }
    }
    var selected: Bool {
        if attr("AXValue") as? Bool == true { return true }
        var row: Node? = self
        for _ in 0...3 {
            if row?.attr("AXSelected") as? Bool == true { return true }
            row = row?.node("AXParent")
        }
        return false
    }
    var remove: Bool { ["移除此选择", "Remove this selection"].contains(help) }
    var folder: Bool { ["文件夹", "Folder", "Folders"].contains(label) }
}

private struct Window {
    let main: Node
    let content: Node
    let sidebar: Node?
    init?(_ app: Node) {
        guard let window = app.node("AXMainWindow") ?? app.minimizedWindow else { return nil }
        main = window
        let panes = window.find(5) { $0.role == "AXSplitGroup" }?.children.filter { $0.role != "AXSplitter" } ?? []
        sidebar = panes.count > 1 ? panes.first : nil
        content = panes.last ?? window
    }
    var composer: Node? {
        content.find(10) {
            guard $0.role == "AXTextArea" else { return false }
            return !$0.label.isEmpty || $0.help.contains("Gemini") || $0.attr("AXEditable") as? Bool == true
        }
    }
    var busy: Bool { content.find(9) { $0.id == "stop_button" } != nil }
    func owns(_ conversation: String?) -> Bool {
        guard let conversation else { return true }
        return chat(conversation)?.selected == true
    }
    var chats: [Node] { sidebar?.all(13) { $0.id.hasPrefix("sidebar.conversation.") } ?? [] }
    func chat(_ id: String) -> Node? { sidebar?.find(13) { $0.id == id } }
    func hasChip(_ mount: String) -> Bool {
        content.find(9) { $0.role == "AXButton" && $0.label == mount && $0.help == mount } != nil
            && content.find(9) { $0.remove } != nil
    }
    func validate(_ mount: String? = nil) throws {
        let chips = mount == nil ? [] : content.all(9) {
            $0.role == "AXButton" && !$0.label.isEmpty && $0.label == $0.help
        }.map(\.label)
        try Composer(value: composer?.attr("AXValue") as? String, chips: chips,
                     removable: mount != nil && content.find(9) { $0.remove } != nil,
                     busy: mount != nil && busy).validate(mount: mount)
    }
}

public actor GeminiUI {
    public static let shared = GeminiUI()
    public static let bundle = "com.google.GeminiMacOS"
    public static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.processIdentifier
    }

    private var observer: AXEvents?
    private var termination: NSObjectProtocol?
    private var launch: NSObjectProtocol?
    private var app = Node(element: AXUIElementCreateSystemWide())
    private var window: Window? { Window(app) }

    private func bind() throws -> AXEvents {
        guard let pid = Self.pid else { throw UIError.appClosed }
        guard geminiTrusted() else { throw AXFailure.permissionDenied }
        if let observer, observer.pid == pid { return observer }
        observer?.stop()
        let center = NSWorkspace.shared.notificationCenter
        if let termination { center.removeObserver(termination) }
        if launch == nil {
            launch = center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == GeminiUI.bundle else { return }
                Task { _ = try? await self?.bind() }
            }
        }
        app = Node(element: AXUIElementCreateApplication(pid))
        let events = AXEvents(pid: pid)
        observer = events
        termination = center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                         object: nil, queue: nil) { note in
            guard let closed = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  closed.processIdentifier == pid else { return }
            events.stop()
        }
        return events
    }

    public func events() throws -> AsyncStream<AXAppEvent> { try bind().subscribe() }

    // Closing the last window can leave Gemini hidden with only its menu bar.
    public func waitForHiddenWindow(until deadline: ContinuousClock.Instant,
                                    onWait: @Sendable () throws -> Void) async throws {
        guard let client = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).first,
              client.isHidden else { return }
        let events = try bind()
        guard window == nil else { return }
        try onWait()
        let stream = events.subscribe(timeout: ContinuousClock.now.duration(to: deadline))
        do {
            guard try await waitForEvent(stream, until: { self.window?.composer != nil }) else {
                throw UIError.windowTimeout
            }
        } catch is CancellationError where ContinuousClock.now >= deadline {
            throw UIError.windowTimeout
        }
    }

    private func wait(_ seconds: Double = 2, until ready: () -> Bool) async throws -> Bool {
        try await waitForEvent(bind().subscribe(timeout: .seconds(seconds)), until: ready)
    }

    func waitForEvent(_ stream: AsyncStream<AXAppEvent>, until ready: () -> Bool) async throws -> Bool {
        if ready() { return true }
        for await event in stream {
            if event == .terminated { throw UIError.appClosed }
            if ready() { return true }
            if event == .deadline { break }
        }
        try Task.checkCancellation()
        return false
    }

    private var modelName: String? {
        guard let button = window?.content.find(10, { $0.id == "tab_stop_model_selector" ||
            $0.label.contains("选择模型") || $0.label.lowercased().contains("select model") })
        else { return nil }
        return button.label.split(whereSeparator: { $0 == "," || $0 == "，" }).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public func models() async throws -> [String] {
        _ = try bind()
        guard let w = window else { throw UIError.noWindow }
        try w.validate()
        guard !w.busy else { throw UIError.busy }
        let id = w.chats.first(where: { $0.selected })?.id
        return try await selectModel(nil, conversation: id)
    }

    private func restore(_ original: String, conversation: String?) async throws {
        guard modelName != original else { return }
        // A cancelled request must still finish restoring the original model.
        do { _ = try await Task { try await self.cycleModels(original, conversation: conversation) }.value }
        catch { throw UIError.modelRestoreFailed }
    }

    private func selectModel(_ name: String?, conversation: String?) async throws -> [String] {
        guard let original = modelName else { throw UIError.notReady }
        do { return try await cycleModels(name, conversation: conversation) }
        catch let lock as ScreenLockSleepSnapshot { throw lock }
        catch {
            try await restore(original, conversation: conversation)
            throw error
        }
    }

    // GeminiDock's Next Model approach avoids presenting a picker. Never continue in a different chat.
    private func cycleModels(_ name: String?, conversation: String?) async throws -> [String] {
        guard let original = modelName, !original.isEmpty else { throw UIError.notReady }
        let target = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        var options = [original]
        if let target, original.caseInsensitiveCompare(target) == .orderedSame { return options }
        guard let next = app.node("AXMenuBar")?.find(6, {
            ["下一个模型", "Next Model"].contains($0.string("AXTitle"))
        }) else { throw UIError.notReady }
        for _ in 0..<16 {
            try Task.checkCancellation()
            guard let current = modelName, let w = window, !w.busy,
                  w.chats.first(where: { $0.selected })?.id == conversation else { throw UIError.notReady }
            try ScreenLockSleepSnapshot.checkBeforeAction()
            AXUIElementPerformAction(next.element, kAXPressAction as CFString)
            _ = try await wait(1.5) { self.modelName.map { $0 != current } == true }
            guard let selected = modelName, let updated = window,
                  updated.chats.first(where: { $0.selected })?.id == conversation else { throw UIError.notReady }
            guard selected != current else { throw UIError.notReady }
            if selected == original {
                if target != nil { throw ModelUnavailable(options: options) }
                return options
            }
            if let target, selected.caseInsensitiveCompare(target) == .orderedSame { return options }
            guard !options.contains(selected) else { throw UIError.modelRestoreFailed }
            options.append(selected)
        }
        throw UIError.modelRestoreFailed
    }

    private func send(_ text: String, mount: String, conversation: String?) async throws -> Delivery {
        guard let current = window, let editor = current.composer else { throw UIError.notReady }
        try current.validate(mount)
        if let conversation, current.chat(conversation)?.selected != true { throw UIError.missingConversation }
        try ScreenLockSleepSnapshot.checkBeforeAction()
        guard AXUIElementSetAttributeValue(editor.element, kAXValueAttribute as CFString, text as CFString) == .success
        else { throw UIError.cannotSend }
        do { return try await pressSend(text, mount: mount, conversation: conversation) }
        catch let lock as ScreenLockSleepSnapshot {
            guard let conversation else { throw lock }
            throw LockedDraft(lock: lock, conversation: conversation)
        }
    }

    private func pressSend(_ text: String, mount: String, conversation: String?) async throws -> Delivery {
        let ready = try await wait(until: { self.window?.content.find(10) { $0.id == "send_button" } != nil })
        try ScreenLockSleepSnapshot.checkBeforeAction()
        guard ready,
              let fresh = window, fresh.hasChip(mount), fresh.composer?.string("AXValue") == text,
              fresh.owns(conversation),
              let button = fresh.content.find(10, { $0.id == "send_button" }) else { throw UIError.cannotSend }
        try ScreenLockSleepSnapshot.checkBeforeAction()
        // Once press is attempted even a messaging timeout may mean success.
        AXUIElementPerformAction(button.element, kAXPressAction as CFString)
        var result = Delivery.maybeSent
        _ = try? await wait(1.2) {
            guard let w = self.window, w.owns(conversation) else { return false }
            result = Composer.delivery(cleared: w.composer?.attr("AXValue") as? String == "", running: w.busy)
            return result == .sent
        }
        return result
    }

    // Gemini often writes DONE several seconds before the composer becomes reusable.
    public func waitForIdle(conversation: String) async throws -> Bool {
        try await wait(20) {
            guard let w = self.window, let chat = w.chat(conversation) else { return false }
            if chat.selected { return !w.busy }
            return !["进行中", "正在", "in progress", "running"].contains { chat.label.lowercased().contains($0) }
        }
    }

    public func dispatch(conversation: String, mount: String, text: String, model: String?, resumeDraft: Bool) async throws -> Delivery {
        _ = try bind()
        guard let current = window else { throw UIError.noWindow }
        if resumeDraft {
            // Resume only our unchanged text in the same selected chat. Never retype a lost draft.
            guard current.owns(conversation), !current.busy, current.composer?.string("AXValue") == text else {
                throw UIError.draft
            }
            return try await pressSend(text, mount: mount, conversation: conversation)
        }
        try current.validate()
        guard let button = current.chat(conversation) else { throw UIError.missingConversation }
        if !button.selected {
            // AXPress can report failure after changing the selected row. Confirm via AX state.
            try ScreenLockSleepSnapshot.checkBeforeAction()
            AXUIElementPerformAction(button.element, kAXPressAction as CFString)
            // The sidebar can switch before the new editor replaces the old one.
            guard try await wait(4, until: {
                guard let next = self.window, next.owns(conversation), next.hasChip(mount),
                      let editor = next.composer, editor.attr("AXValue") is String else { return false }
                return true
            }) else {
                guard let current = window, current.owns(conversation) else { throw UIError.notReady }
                if !current.hasChip(mount) { throw UIError.mountMismatch }
                throw UIError.noComposer
            }
        }
        guard let selected = window else { throw UIError.notReady }
        try selected.validate(mount)
        let original = modelName
        if let model { _ = try await selectModel(model, conversation: conversation) }
        do { return try await send(text, mount: mount, conversation: conversation) }
        catch let draft as LockedDraft { throw draft }
        catch let lock as ScreenLockSleepSnapshot { throw lock }
        catch {
            if model != nil, let original { try await restore(original, conversation: conversation) }
            throw error
        }
    }

    public func prepare(root: URL) async throws -> String {
        _ = try bind()
        guard let current = window else { throw UIError.noWindow }
        try current.validate()
        let before = Set(current.chats.map(\.id))
        guard let new = current.main.find(10, { ["发起新对话", "New Chat", "New chat"].contains($0.label) })
        else { throw AXFailure.taskModeUnavailable }
        try new.press()
        guard try await wait(until: { self.window?.content.find(10) { $0.folder || $0.id == "chat-input-mode-assign" } != nil })
        else { throw AXFailure.taskModeUnavailable }
        if window?.content.find(10, { $0.folder }) == nil {
            try window?.content.find(10) { $0.id == "chat-input-mode-assign" }?.press()
        }
        guard try await wait(until: { self.window?.content.find(10) { $0.folder } != nil }),
              let folder = window?.content.find(10, { $0.folder }) else { throw AXFailure.taskModeUnavailable }
        AXUIElementSetMessagingTimeout(folder.element, 0.3)
        try ScreenLockSleepSnapshot.checkBeforeAction()
        AXUIElementPerformAction(folder.element, kAXPressAction as CFString)
        _ = try await wait { self.window?.main.find(14) { $0.role == "AXMenuItem" && !$0.string("AXValue").isEmpty } != nil }
        guard let menu = window?.main.find(14, { $0.role == "AXMenu" }) else { throw UIError.notReady }
        guard let item = menu.find(8, { $0.role == "AXMenuItem" && ($0.string("AXValue") as NSString).expandingTildeInPath == root.path }) else {
            try ScreenLockSleepSnapshot.checkBeforeAction()
            AXUIElementPerformAction(menu.element, kAXCancelAction as CFString)
            throw UIError.mountMismatch
        }
        try item.press()
        let mount = root.lastPathComponent
        guard try await wait(until: { self.window?.hasChip(mount) == true }) else { throw UIError.mountMismatch }
        let marker = UUID().uuidString
        _ = try await send("GeminiRider \(marker) 初始化任务。只回复 OK，不要读取、修改任何文件。", mount: mount, conversation: nil)
        var created: String?
        guard try await wait(90, until: {
            guard let w = self.window, let chat = w.chats.first(where: { !before.contains($0.id) && $0.selected }),
                  w.hasChip(mount), !w.busy, w.composer?.attr("AXValue") as? String == "",
                  w.content.find(15, { $0.string("AXValue").contains(marker) || $0.label.contains(marker) }) != nil
            else { return false }
            created = chat.id
            return true
        }), let created else { throw UIError.notReady }
        return created
    }
}

extension GeminiUI {
    public func handleCard(conversation: String, mount: String, account: String, task: UUID) {
        guard let w = window, w.chat(conversation)?.selected == true,
              w.content.find(14, { ["tab_stop_允许", "tab_stop_Allow"].contains($0.id) }) != nil,
              w.hasChip(mount), (try? ConnectedFolders().userAlias) == account,
              w.content.all(16, { $0.role == "AXHeading" }).last?.label.contains(task.uuidString) == true
        else { return }
        let prompts = w.content.all(16) { node in
            guard ["AXHeading", "AXStaticText"].contains(node.role) else { return false }
            return [node.label, node.string("AXValue"), node.string("AXTitle")].contains {
                $0.wholeMatch(of: /(?:要运行\s*|Do you want to run\s+)[“「"]([^”」"\n]+)[”」"](?:\s*吗)?[?？]/) != nil
            }
        }
        guard prompts.count == 1, let card = prompts.first?.node("AXParent") else { return }
        let buttons = card.all(3) {
            $0.role == "AXButton" && ["tab_stop_允许", "tab_stop_Allow"].contains($0.id)
                && ["允许", "Allow"].contains($0.label)
        }
        if buttons.count == 1, window?.chat(conversation)?.selected == true { try? buttons[0].press() }
    }
}
