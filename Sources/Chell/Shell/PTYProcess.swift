import Foundation
import CPTY

/// A child process (the shell) attached to a pseudo terminal.
final class PTYProcess {
    let pid: pid_t
    let fd: Int32
    private let readSource: DispatchSourceRead
    private let exitSource: DispatchSourceProcess
    private let writeQueue = DispatchQueue(label: "chell.pty.write")
    private let lock = NSLock()
    private var pending: [UInt8] = []
    private var scheduled = false
    private var closed = false

    /// Called on the main thread with batches of output.
    var onOutput: (([UInt8]) -> Void)?
    /// Called on the main thread once the child exits.
    var onExit: ((Int32) -> Void)?

    init?(executable: String, args: [String], env: [String: String], cwd: String, cols: Int, rows: Int) {
        var masterFD: Int32 = -1
        let argv = args.map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        let pid = executable.withCString { path in
            cwd.withCString { cwdPtr in
                chell_spawn(path, argv, envp, cwdPtr, UInt16(rows), UInt16(cols), &masterFD)
            }
        }
        guard pid > 0, masterFD >= 0 else { return nil }
        self.pid = pid
        self.fd = masterFD
        let flags = fcntl(masterFD, F_GETFL)
        _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)

        readSource = DispatchSource.makeReadSource(fileDescriptor: masterFD, queue: DispatchQueue(label: "chell.pty.read", qos: .userInteractive))
        exitSource = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)

        readSource.setEventHandler { [weak self] in self?.readAvailable() }
        readSource.setCancelHandler { [fd = masterFD] in close(fd) }
        exitSource.setEventHandler { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            waitpid(self.pid, &status, WNOHANG)
            // Drain anything left before reporting the exit.
            self.flushToMain()
            DispatchQueue.main.async { self.onExit?(status) }
        }
        readSource.resume()
        exitSource.resume()
    }

    deinit { terminate() }

    private func readAvailable() {
        var buf = [UInt8](repeating: 0, count: 128 * 1024)
        while true {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                lock.lock()
                pending.append(contentsOf: buf[0..<n])
                let needSchedule = !scheduled
                scheduled = true
                lock.unlock()
                if needSchedule { DispatchQueue.main.async { [weak self] in self?.deliver() } }
                if n < buf.count { break }
            } else {
                if n == 0 || (errno != EAGAIN && errno != EINTR) { readSource.suspendIfNeeded(self) }
                break
            }
        }
    }

    fileprivate var suspended = false

    private func flushToMain() {
        lock.lock()
        let needSchedule = !scheduled && !pending.isEmpty
        if needSchedule { scheduled = true }
        lock.unlock()
        if needSchedule { DispatchQueue.main.async { [weak self] in self?.deliver() } }
    }

    private func deliver() {
        lock.lock()
        let data = pending
        pending.removeAll(keepingCapacity: true)
        scheduled = false
        lock.unlock()
        if !data.isEmpty { onOutput?(data) }
    }

    func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        writeQueue.async { [weak self] in
            guard let self, !self.closed else { return }
            var offset = 0
            while offset < bytes.count {
                let n = bytes.withUnsafeBytes { Darwin.write(self.fd, $0.baseAddress! + offset, bytes.count - offset) }
                if n > 0 { offset += n }
                else if n < 0 && (errno == EAGAIN || errno == EINTR) { usleep(1000) }
                else { break }
            }
        }
    }

    func resize(cols: Int, rows: Int, pixelWidth: Int, pixelHeight: Int) {
        _ = chell_set_size(fd, UInt16(clamping: rows), UInt16(clamping: cols),
                           UInt16(clamping: pixelWidth), UInt16(clamping: pixelHeight))
    }

    /// True when the program reading the terminal has echo off in canonical mode (a password prompt).
    var isPasswordPrompt: Bool { !closed && chell_is_password_mode(fd) == 1 }

    /// Name of the foreground process (e.g. "vim"), if it is not the shell itself.
    var foregroundProcessName: String? {
        guard !closed else { return nil }
        let pgrp = chell_foreground_pgrp(fd)
        guard pgrp > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: 256)
        guard chell_proc_name(pgrp, &buf, Int32(buf.count)) > 0 else { return nil }
        return String(cString: buf)
    }

    var hasForegroundChild: Bool {
        guard !closed else { return false }
        let pgrp = chell_foreground_pgrp(fd)
        return pgrp > 0 && pgrp != pid
    }

    var currentDirectory: String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard chell_proc_cwd(pid, &buf, Int32(buf.count)) == 1 else { return nil }
        return String(cString: buf)
    }

    func terminate() {
        guard !closed else { return }
        closed = true
        kill(pid, SIGHUP)
        exitSource.cancel()
        if suspended { readSource.resume() }
        readSource.cancel()
    }
}

private extension DispatchSourceRead {
    func suspendIfNeeded(_ p: PTYProcess) {
        guard !p.suspended else { return }
        p.suspended = true
        suspend()
    }
}
