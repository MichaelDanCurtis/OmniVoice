import AppKit
import Darwin
import Foundation

/// Publishes only the live dictation phase to an owned, same-user directory.
@MainActor
final class DeckDictationStatusPublisher {
    enum Phase: String, Encodable, Sendable {
        case ready, starting, listening, transcribing, processing, unavailable
    }

    private struct Snapshot: Encodable, Sendable {
        let version = 1
        let processIdentifier: pid_t
        let processLaunchDate: TimeInterval
        let updatedAtUptime: TimeInterval
        let phase: Phase
    }

    private nonisolated static let filename = "status-v1.json"
    private static let statusDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        .first?.appendingPathComponent("OmniCadence/StreamPadStatus", isDirectory: true)
    private let writeQueue = DispatchQueue(label: "com.omnicadence.streampad-status", qos: .utility)
    private var heartbeat: Timer?
    private var launchDate: TimeInterval?
    private var lastPhase: Phase?

    func start() {
        guard heartbeat == nil, let launch = NSRunningApplication.current.launchDate else { return }
        launchDate = launch.timeIntervalSince1970
        // State transitions publish immediately; keep only a low-frequency coalesced
        // liveness heartbeat (60s + 15s tolerance) instead of hammering the SSD every 2s.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let phase = self.lastPhase else { return }
                self.publish(phase, force: true)
            }
        }
        timer.tolerance = 15
        heartbeat = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        publish(.unavailable)
        heartbeat?.invalidate()
        heartbeat = nil
        launchDate = nil
        lastPhase = nil
        // The reader checks the app instance before accepting any leftover snapshot.
    }

    func publish(_ phase: Phase, force: Bool = false) {
        guard let launchDate, let directory = Self.statusDirectory, force || phase != lastPhase else { return }
        lastPhase = phase
        let status = Snapshot(processIdentifier: getpid(), processLaunchDate: launchDate,
                              updatedAtUptime: ProcessInfo.processInfo.systemUptime, phase: phase)
        writeQueue.async { Self.write(status, in: directory) }
    }

    private nonisolated static func write(_ status: Snapshot, in directory: URL) {
        let files = FileManager.default
        guard let data = try? JSONEncoder().encode(status) else { return }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        } catch { return }

        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { return }
        defer { Darwin.close(parent) }
        var directoryInfo = stat()
        guard fstat(parent, &directoryInfo) == 0, directoryInfo.st_uid == geteuid(),
              directoryInfo.st_mode & 0o077 == 0 else { return }

        let temporary = ".status-\(UUID().uuidString)"
        let fd = openat(parent, temporary, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        defer {
            Darwin.close(fd)
            unlinkat(parent, temporary, 0)
        }
        do { try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data) }
        catch { return }
        // Rename within the verified directory, so the reader never sees a partial status.
        renameat(parent, temporary, parent, filename)
    }
}
