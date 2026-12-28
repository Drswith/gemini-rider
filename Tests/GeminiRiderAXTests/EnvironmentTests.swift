import Foundation
import Testing
@testable import GeminiRiderAX

@Test func protobuf() throws {
    let data = Data([8, 128, 1, 17] + [UInt8](repeating: 0, count: 8) + [26, 1, 70, 34, 1, 65, 45, 0, 0, 0, 0])
    #expect(try ConnectedFolders.activeAlias(data) == "A")
    for bytes: [UInt8] in [[], [34, 2, 1], [34, 0], [34, 1, 255], [32, 4], [34] + Array(repeating: 255, count: 10)] {
        #expect(throws: CocoaError.self) { try ConnectedFolders.activeAlias(Data(bytes)) }
    }
}

@Test func isolatedBookmarks() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: home) }
    func directory(_ name: String) throws -> URL {
        let url = home.appending(path: name)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }
    func identity(_ url: URL) throws -> AnyHashable {
        let values = try url.resourceValues(forKeys: [.fileResourceIdentifierKey])
        return try #require(values.fileResourceIdentifier as? AnyHashable)
    }
    let first = try directory("work")
    let second = try directory("work-other")
    let child = try directory("work/project")
    let outside = try directory("unmounted")
    let link = first.appending(path: "escape")
    try fm.createSymbolicLink(at: link, withDestinationURL: outside)
    let config = try directory("Library/Application Support/com.google.GeminiMacOS").appending(path: "account_config")
    try Data([34, 1, 65]).write(to: config)
    let preferences = try directory("Library/Preferences").appending(path: "com.google.GeminiMacOS.plist")
    let plist = try ["A_connected_folders_bookmarks": ["1": first.bookmarkData()],
                     "B_connected_folders_bookmarks": ["2": second.bookmarkData()]]
    try PropertyListEncoder().encode(plist).write(to: preferences)
    let a = try ConnectedFolders(home: home, alias: nil)
    let parent = try #require(a.root(for: child))
    #expect(try identity(parent) == identity(first))
    #expect(a.root(for: second) == nil)
    #expect(a.root(for: outside) == nil)
    #expect(a.root(for: link) == nil)
    let b = try ConnectedFolders(home: home, alias: "B")
    let other = try #require(b.root(for: second))
    #expect(try identity(other) == identity(second))
    #expect(b.root(for: child) == nil)
    #expect(try ConnectedFolders(home: home, alias: "missing").roots.isEmpty)
}

private typealias Snapshot = ScreenLockSleepSnapshot

private func sample(locked: Bool = true, asleep: Bool = true, ui: Bool? = false,
                    key: Int32? = 0, saver: Bool = false, grace: Double? = 15) -> Snapshot {
    Snapshot(screenLocked: locked, displayAsleep: asleep, lockUI: ui,
             keybag: key, saver: saver, remaining: grace)
}

@Test func passwordLock() async throws {
    for snapshot in [sample(ui: true), sample(key: 1), sample(grace: 5), sample(grace: -1)] {
        let start = ContinuousClock.now
        do {
            try await Snapshot.prepare(read: { snapshot }, wake: { Issue.record("woke") },
                                       stop: { Issue.record("stopped saver") })
            Issue.record("accepted a locked session")
        } catch let failure as Snapshot {
            let elapsed = start.duration(to: .now)
            #expect(elapsed < .milliseconds(100))
            #expect(failure.isPasswordRequired())
            let report = failure.diagnostic
            #expect(JSONSerialization.isValidJSONObject(report))
            for key in ["screen_locked", "display_asleep", "password_required", "keybag_lock_state", "grace_remaining_sec"] {
                #expect(report[key] != nil)
            }
        }
    }
}

@Test func wakeAndDebounce() async throws {
    var sequence = [sample(grace: 5.1), sample(asleep: false, saver: true, grace: nil),
                    sample(asleep: false, key: 2, saver: true), sample(locked: false, asleep: false, key: 3)]
    var events: [String] = []
    try await Snapshot.prepare(read: { sequence.removeFirst() }, wake: { events.append("wake") },
                               stop: { events.append("stop"); #expect(sequence.count == 1) })
    #expect(events == ["wake", "stop"])
}

@Test func unknownNeverWakes() async throws {
    var actions = 0
    let start = ContinuousClock.now
    do {
        try await Snapshot.prepare(read: { sample(ui: nil, key: nil) }, wake: { actions += 1 }, stop: { actions += 1 })
        Issue.record("unknown state accepted")
    } catch let failure as Snapshot {
        #expect(failure.password == nil)
        #expect(JSONSerialization.isValidJSONObject(failure.diagnostic))
        #expect(actions == 0)
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(1200) && elapsed < .seconds(2))
    }
}

@Test func draftAndSend() throws {
    for draft in [" ", "handwritten"] {
        #expect(throws: UIError.draft) { try Composer(value: draft, chips: [], removable: false, busy: false).validate() }
    }
    for (label, remove) in [("project-other", true), ("project", false)] {
        #expect(throws: UIError.mountMismatch) {
            try Composer(value: "", chips: [label], removable: remove, busy: false).validate(mount: "project")
        }
    }
    try Composer(value: "", chips: ["project"], removable: true, busy: false).validate(mount: "project")
    #expect(Composer.delivery(cleared: false, running: false) == .maybeSent)
    #expect(Composer.delivery(cleared: false, running: true) == .sent)
}

@Test func hiddenWindowEvents() async throws {
    let ui = GeminiUI()
    func events(_ values: AXAppEvent...) -> AsyncStream<AXAppEvent> {
        AsyncStream { sink in
            for event in values { sink.yield(event) }
            sink.finish()
        }
    }

    var checks = 0
    let ready = try await ui.waitForEvent(events(.changed)) {
        checks += 1
        return checks == 2
    }
    #expect(ready)
    let expired = try await ui.waitForEvent(events(.layout, .deadline)) { false }
    #expect(!expired)
    await #expect(throws: UIError.appClosed) {
        try await ui.waitForEvent(events(.terminated)) { false }
    }
}
