import Foundation

/// Процесс в псевдотерминале. Все обратные вызовы приходят на главную очередь.
final class PTY {
    private let master: Int32
    private let pid: pid_t
    private var reader: DispatchSourceRead?
    private var watcher: DispatchSourceProcess?
    private let writeQueue = DispatchQueue(label: "otbor.pty.write")

    init?(command: [String], environment: [String: String], directory: String, cols: Int, rows: Int,
          onData: @escaping ([UInt8]) -> Void, onExit: @escaping () -> Void) {
        // Всё готовим до fork: в дочернем процессе до exec выделять память нельзя.
        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0)=\($1)") } + [nil]
        let cwd = strdup(directory)
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
            free(cwd)
        }
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        var fd: Int32 = -1
        let child = argv.withUnsafeMutableBufferPointer { args in
            envp.withUnsafeMutableBufferPointer { env in
                let pid = forkpty(&fd, nil, nil, &size)
                if pid == 0 {
                    var i: Int32 = 3
                    while i < 1024 { close(i); i += 1 }
                    chdir(cwd!)
                    execve(args[0], args.baseAddress!, env.baseAddress!)
                    _exit(127)
                }
                return pid
            }
        }
        guard child > 0 else { return nil }
        pid = child
        master = fd
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak reader] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &buffer, buffer.count)
            if n > 0 { onData(Array(buffer[0..<n])) } else if n == 0 || (errno != EAGAIN && errno != EINTR) { reader?.cancel() }
        }
        let queue = writeQueue
        reader.setCancelHandler { queue.async { close(fd) } }
        reader.resume()
        self.reader = reader

        let watcher = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        // Держим себя до выхода процесса, иначе после остановки остался бы зомби.
        watcher.setEventHandler { [self] in
            var status: Int32 = 0
            waitpid(child, &status, 0)
            self.watcher?.cancel()
            self.watcher = nil
            onExit()
        }
        watcher.resume()
        self.watcher = watcher
    }

    func write(_ bytes: [UInt8]) {
        guard let reader, !reader.isCancelled else { return }
        let fd = master
        writeQueue.async {
            var offset = 0
            while offset < bytes.count {
                let n = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                if n > 0 { offset += n; continue }
                guard errno == EAGAIN || errno == EINTR else { return }
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&p, 1, 2000) == 0 { return }
            }
        }
    }

    func resize(cols: Int, rows: Int) {
        guard let reader, !reader.isCancelled else { return }
        var size = winsize(ws_row: UInt16(rows), ws_col: UInt16(cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    /// Как закрытие окна терминала: программы получают SIGHUP и завершаются сами.
    func hangUp() {
        kill(-pid, SIGHUP)
        reader?.cancel()
    }
}
