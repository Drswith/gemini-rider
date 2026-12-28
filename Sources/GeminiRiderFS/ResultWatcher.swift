import Foundation

public struct ProgressSnapshot: Sendable {
    public let text: String
    public let bytes: Int
    public let updated: Double
    public let done: Bool
}

public struct Round: Sendable {
    public let files: TaskFiles
    public let instruction: String
    public let history: Data

    public func watch(timeout: Duration, progress: @Sendable (ProgressSnapshot) async throws -> Void) async throws {
        let (events, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        func observe(_ fd: Int32) -> DispatchSourceFileSystemObject {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .global())
            source.setEventHandler { continuation.yield(()) }
            source.setCancelHandler { close(fd) }
            source.activate()
            return source
        }
        let dir = open(files.directory.path, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw fileError() }
        let directory = observe(dir)
        var source: DispatchSourceFileSystemObject?
        let timer = Task {
            try await Task.sleep(for: timeout)
            continuation.finish()
        }
        defer {
            timer.cancel()
            source?.cancel()
            directory.cancel()
            continuation.finish()
        }
        var cursor = Data()
        var inode: ino_t?
        var boundary: Int?
        continuation.yield(())
        for await _ in events {
            try Task.checkCancellation()
            var info = stat()
            if lstat(files.result.path, &info) != 0 {
                guard errno == ENOENT else { throw fileError() }
                source?.cancel()
                source = nil
                inode = nil
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
            if inode != info.st_ino {
                let fd = open(files.result.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                if fd < 0 {
                    if errno == ENOENT { continue }
                    throw fileError()
                }
                source?.cancel()
                source = observe(fd)
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
                inode = info.st_ino
                boundary = nil
                cursor.removeAll(keepingCapacity: true)
            }
            guard let source else { continue }
            if info.st_size < cursor.count {
                cursor.removeAll(keepingCapacity: true)
                boundary = nil
            }
            guard info.st_size > cursor.count else { continue }
            let handle = FileHandle(fileDescriptor: source.handle, closeOnDealloc: false)
            try handle.seek(toOffset: UInt64(cursor.count))
            guard let chunk = try handle.readToEnd(), !chunk.isEmpty else { continue }
            cursor.append(chunk)
            var current = stat()
            guard lstat(files.result.path, &current) == 0, current.st_ino == inode else { continue }
            // Replacements may contain either full history or just the new response.
            if boundary == nil {
                if history.starts(with: cursor) { continue }
                boundary = cursor.starts(with: history) ? history.count : 0
            }
            guard let boundary else { continue }
            let bytes = cursor.dropFirst(boundary)
            var end = bytes[...]
            if end.last == 10 {
                end = end.dropLast()
                if end.last == 13 { end = end.dropLast() }
            }
            let done = end.suffix(4).elementsEqual("DONE".utf8)
                && (end.count == 4 ? boundary == 0 || history.last == 10 : end.dropLast(4).last == 10)
            let text = String(decoding: bytes.suffix(8192).drop(while: { $0 & 0xc0 == 0x80 }), as: UTF8.self)
            try await progress(ProgressSnapshot(text: text, bytes: bytes.count,
                updated: Date().timeIntervalSince1970, done: done))
            if done { return }
        }
        try Task.checkCancellation()
        throw POSIXError(.ETIMEDOUT)
    }
}
