import AppKit
import ApplicationServices
import Synchronization

public enum AXAppEvent: Sendable { case changed, layout, terminated, deadline }

// The observer and its run loop live on one thread. Only stream continuations cross threads.
final class AXEvents: Sendable {
    let pid: pid_t
    private struct Listener: Sendable {
        let sink: AsyncStream<AXAppEvent>.Continuation
        let layoutOnly: Bool
    }
    private let sinks = Mutex<[UUID: Listener]>([:])
    private let workerState = Mutex<(loop: CFRunLoop?, stopped: Bool)>((nil, false))

    init(pid: pid_t) {
        self.pid = pid
        let worker = Thread { [weak self] in self?.run() }
        worker.name = "GeminiRider.AXObserver"
        worker.start()
    }

    func subscribe(timeout: Duration? = nil) -> AsyncStream<AXAppEvent> {
        let id = UUID()
        let (stream, sink) = AsyncStream<AXAppEvent>.makeStream(bufferingPolicy: .bufferingNewest(1))
        sinks.withLock { $0[id] = Listener(sink: sink, layoutOnly: timeout == nil) }
        if workerState.withLock({ $0.stopped }) { sink.yield(.terminated); sink.finish() }
        let timer = timeout.map { delay in
            Task {
                try await Task.sleep(for: delay)
                sink.yield(.deadline)
                sink.finish()
            }
        }
        sink.onTermination = { [weak self] _ in
            timer?.cancel()
            self?.sinks.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    private func emit(_ event: AXAppEvent) {
        let listeners = sinks.withLock { Array($0.values) }
        for listener in listeners where !listener.layoutOnly || event != .changed {
            let sink = listener.sink
            sink.yield(event)
            if event == .terminated { sink.finish() }
        }
    }

    func stop() {
        workerState.withLock {
            $0.stopped = true
            if let loop = $0.loop { CFRunLoopStop(loop) }
        }
        emit(.terminated)
    }

    private func run() {
        var ref: AXObserver?
        let result = AXObserverCreate(pid, { _, _, name, context in
            guard let context else { return }
            let layout = ["AXCreated", "AXLayoutChanged"].contains(name as String)
            Unmanaged<AXEvents>.fromOpaque(context).takeUnretainedValue().emit(layout ? .layout : .changed)
        }, &ref)
        guard result == .success, let observer = ref else { stop(); return }
        let app = AXUIElementCreateApplication(pid)
        guard workerState.withLock({ state in
            state.loop = CFRunLoopGetCurrent()
            return !state.stopped
        }) else { return }
        defer { workerState.withLock { $0.loop = nil } }
        let loop = CFRunLoopGetCurrent()
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(loop, source, .defaultMode)
        defer { CFRunLoopRemoveSource(loop, source, .defaultMode) }
        for name in ["AXApplicationShown", "AXWindowCreated", "AXMainWindowChanged",
                     "AXValueChanged", "AXUIElementDestroyed", "AXFocusedUIElementChanged",
                     "AXLayoutChanged", "AXCreated", "AXSelectedChildrenChanged", "AXMenuOpened", "AXTitleChanged"] {
            AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        emit(.changed)
        withExtendedLifetime(observer) { CFRunLoopRun() }
    }
}
