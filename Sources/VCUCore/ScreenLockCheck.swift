import Darwin
import Foundation

/// Only the daemon's fixed, read-only command is exposed to the power loop.
enum ScreenLockCheck {
    enum Result: String, Sendable {
        case on, off, launchFailed, timedOut, failed, unreadable, unrecognized
    }

    static func query() -> Result {
        run(["/usr/sbin/sysadminctl", "-screenLock", "status"], timeout: .seconds(2))
    }

    // Internal for tests. Avoid Foundation's child-exit notifications and nested run loops.
    // Each probe owns its child. No process identifier comes from a client.
    static func run(_ command: [String], timeout: Duration) -> Result {
        let pipe = Pipe()
        let input = pipe.fileHandleForReading
        let output = pipe.fileHandleForWriting
        defer { try? input.close() }
        let fd = input.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { return .unreadable }
        let deadline = ContinuousClock.now + timeout
        guard let pid = spawn(command, writingTo: output.fileDescriptor) else { return .launchFailed }
        try? output.close()

        var status: Int32 = 0
        while true {
            let observed = waitpid(pid, &status, WNOHANG)
            if observed == pid { break }
            if observed == -1 {
                if errno == EINTR { continue }
                return .failed
            }
            if ContinuousClock.now >= deadline {
                // waitpid just confirmed this exact child is still ours. It cannot be
                // assigned to a different process before we reap it. Never signal later.
                _ = Darwin.kill(pid, SIGKILL)
                // Reap off the query path. Keep one waiter for this specific child.
                DispatchQueue.global(qos: .utility).async {
                    while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
                }
                return .timedOut
            }
            usleep(10_000)
        }
        guard ContinuousClock.now <= deadline else { return .timedOut }
        guard status == 0 else { return .failed }

        // The expected output is a single short line. Never block for EOF if
        // a descendant inherited the write end. Refuse truncated or oversized data.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= 16_384 {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            if n == 0 {
                guard let text = String(data: data, encoding: .utf8) else { return .unreadable }
                return parse(text)
            }
            data.append(contentsOf: buffer.prefix(n))
        }
        return .unreadable
    }

    static func parse(_ text: String) -> Result {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = #/(?:(?:\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+ )?sysadminctl\[\d+:\d+\] )?screenLock is (on|off)/#
        guard let verdict = line.wholeMatch(of: status) else { return .unrecognized }
        return verdict.1 == "off" ? .off : .on
    }

    private static func spawn(_ command: [String], writingTo fd: Int32) -> pid_t? {
        guard !command.isEmpty, fd > STDERR_FILENO else { return nil }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attrs: posix_spawnattr_t?
        guard posix_spawnattr_init(&attrs) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attrs) }
        guard posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, fd, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, fd, STDERR_FILENO) == 0
        else { return nil }

        var args = command.map { strdup($0) }
        defer { args.forEach { free($0) } }
        guard let executable = args[0], !args.contains(where: { $0 == nil }) else { return nil }
        args.append(nil)
        var pid: pid_t = 0
        // The absolute system executable needs no client environment.
        var env: [UnsafeMutablePointer<CChar>?] = [nil]
        guard posix_spawn(&pid, executable, &actions, &attrs, &args, &env) == 0,
              pid > 0 else { return nil }
        return pid
    }
}
