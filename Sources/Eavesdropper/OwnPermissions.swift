import Darwin
import Foundation

/// macOS charges privacy permissions (Microphone, Screen Recording, system audio, Automation) to the
/// "responsible" process: for a binary started from a shell, that is the terminal or agent that started it
/// (Terminal, Claude), not Eavesdropper. So a command-line mode re-launches itself disclaiming that link:
/// the copy doing the work is responsible for itself, and every prompt and grant is Eavesdropper's.
/// The first copy only relays: same stdin/stdout/stderr, signals passed on, the copy's exit status returned.

@_silgen_name("responsibility_spawnattrs_setdisclaim")
private func responsibility_spawnattrs_setdisclaim(_ attrs: UnsafeMutablePointer<posix_spawnattr_t?>, _ disclaim: Int32) -> Int32

private let disclaimedKey = "EAVESDROPPER_OWN_PERMISSIONS"
nonisolated(unsafe) private var workerPID: pid_t = 0

/// True in the re-launched copy of a command-line mode.
private var ownsPermissions: Bool { ProcessInfo.processInfo.environment[disclaimedKey] != nil }

/// For a command-line mode run from a shell: re-launch as a process responsible for its own permissions,
/// wait for it, and exit with its status. Returns only in the copy that should do the work.
func claimOwnPermissions(_ args: [String]) {
    guard args.dropFirst().contains(where: { $0.hasPrefix("--") }) else { return } // opened as the menu bar app
    if ownsPermissions {
        dieWithParent()
        return
    }
    var attrs: posix_spawnattr_t?
    posix_spawnattr_init(&attrs)
    defer { posix_spawnattr_destroy(&attrs) }
    guard responsibility_spawnattrs_setdisclaim(&attrs, 1) == 0 else {
        log("could not disclaim the parent's permissions; prompts will name the program that started this")
        return
    }
    let path = Bundle.main.executablePath ?? args[0]
    let env = ProcessInfo.processInfo.environment.merging([disclaimedKey: "1"]) { $1 }.map { "\($0)=\($1)" }
    var pid: pid_t = 0
    let status = withCStrings(args) { argv in
        withCStrings(env) { envp in posix_spawn(&pid, path, nil, &attrs, argv, envp) }
    }
    guard status == 0 else {
        log("could not re-launch on Eavesdropper's own permissions (\(String(cString: strerror(status)))); running as is")
        return
    }
    workerPID = pid
    for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
        signal(sig) { kill(workerPID, $0) }
    }
    var result: Int32 = 0
    while waitpid(pid, &result, 0) == -1 && errno == EINTR {}
    if result & 0x7f != 0 { // killed by a signal: die the same way
        signal(result & 0x7f, SIG_DFL)
        kill(getpid(), result & 0x7f)
    }
    exit((result >> 8) & 0xff)
}

/// The worker dies with the relay, the way it would if it were the process killed: a `kill -9` of the
/// command a test or shell started must stop the recording mid-write, not leave it running orphaned.
private func dieWithParent() {
    let parent = getppid()
    Thread.detachNewThread {
        while getppid() == parent { usleep(200_000) }
        kill(getpid(), SIGKILL)
    }
}

private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    let pointers = strings.map { strdup($0) } + [nil]
    defer { pointers.forEach { free($0) } }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}
