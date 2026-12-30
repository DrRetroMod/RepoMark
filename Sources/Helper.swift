import Foundation

/// Runs a command-line tool WITHOUT sharing this app's Full Disk Access.
/// Normally macOS lets child processes use their parent app's privacy permissions.
enum Helper {
    struct Running: Sendable {
        let pid: pid_t
        let out: FileHandle, err: FileHandle

        /// Passes on everything printed so far each time more arrives, then returns the exit status.
        func wait(_ onText: (String) -> Void) -> Int32 {
            var text = ""
            while case let chunk = err.availableData, !chunk.isEmpty {
                text += String(decoding: chunk, as: UTF8.self)
                onText(text)
            }
            return Helper.reap(pid)
        }
        func stop() { kill(pid, SIGTERM) }
    }

    /// Opens an app once this one has quit. With an argument, it opens in the background.
    static func reopenAfterQuit(_ app: URL, argument: String = "") throws {
        _ = try start("/bin/sh", ["-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -n ${3:+-g} \"$2\" --args $3",
            "repomark-restart", String(getpid()), app.path, argument])
    }

    static func run(_ path: String, _ arguments: [String]) throws -> (status: Int32, out: Data, err: Data) {
        let child = try start(path, arguments)
        let output = child.out.readDataToEndOfFile()
        let errors = child.err.readDataToEndOfFile()
        return (reap(child.pid), output, errors)
    }

    private static func reap(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return status
    }

    static func start(_ path: String, _ arguments: [String]) throws -> Running {
        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attr)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawnattr_destroy(&attr); posix_spawn_file_actions_destroy(&actions) }

        // The child answers for its own permissions. If macOS ever drops this call, refuse to run.
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim"),
              unsafeBitCast(symbol, to: Disclaim.self)(&attr, 1) == 0,
              // Don't leak any open files to the child either.
              posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0
        else { throw GitHubError(errorDescription: "Couldn't start the GitHub tool without sharing disk access, so it wasn't started.") }

        let out = Pipe(), err = Pipe()
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out.fileHandleForWriting.fileDescriptor, 1)
        posix_spawn_file_actions_adddup2(&actions, err.fileHandleForWriting.fileDescriptor, 2)

        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { (s: String) in strdup(s) } + [nil]
        var env: [UnsafeMutablePointer<CChar>?] = [
            "HOME=\(NSHomeDirectory())", "USER=\(NSUserName())", "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
        ].map { (s: String) in strdup(s) } + [nil]
        defer { (argv + env).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, path, &actions, &attr, &argv, &env)
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()
        guard code == 0 else {
            throw GitHubError(errorDescription: "Couldn't start the GitHub tool: \(String(cString: strerror(code)))")
        }
        return Running(pid: pid, out: out.fileHandleForReading, err: err.fileHandleForReading)
    }
}
