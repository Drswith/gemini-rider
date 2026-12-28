import AppKit
import Testing
@testable import GeminiRiderAX

@MainActor
@Test func closeShortcutOnly() throws {
    func key(_ text: String, _ flags: NSEvent.ModifierFlags = .command, repeatKey: Bool = false) throws -> CGEvent {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                    windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                    isARepeat: repeatKey, keyCode: text == "q" ? 12 : 13)
        return try #require(event?.cgEvent)
    }
    #expect(try HideOnClose.matches(key("w")))
    #expect(try !HideOnClose.matches(key("q")))
    #expect(try !HideOnClose.matches(key("w", repeatKey: true)))
    for other: NSEvent.ModifierFlags in [[], .shift, .option, .control, .function] {
        let flags: NSEvent.ModifierFlags = other.isEmpty ? [] : other.union(.command)
        #expect(try !HideOnClose.matches(key("w", flags)))
    }
}

@Test func onlyFocusedWindow() {
    let first = AXUIElementCreateApplication(getpid())
    let other = AXUIElementCreateSystemWide()
    #expect(HideOnClose.isLastWindow([first], focused: first))
    #expect(!HideOnClose.isLastWindow([first, other], focused: first))
    #expect(!HideOnClose.isLastWindow([], focused: first))
    #expect(!HideOnClose.isLastWindow([first], focused: other))
}
