import AppKit
import Combine
import TerminalCore
import TerminalRuntime
import UserNotifications

/// A read-only subscription. It never claims control, launches shells or subscribes to frames.
private final class ActivitySubscription {
    let record: TerminalRecord
    private var source: DispatchSourceRead?
    init(_ record: TerminalRecord) { self.record = record }
    func start(deliver: @escaping @MainActor (TerminalPacket?) -> Void) {
        do {
            let client = try TerminalClient(record, statusOnly: true)
            try client.setReadTimeout(seconds: 2)
            let reader = DispatchSource.makeReadSource(fileDescriptor: client.fd, queue: .global(qos: .utility))
            source = reader
            reader.setEventHandler { [weak self] in
                let packet = try? client.receive()
                if packet == nil { self?.source?.cancel() }
                DispatchQueue.main.async { [weak self] in
                    if self != nil { deliver(packet) }
                }
            }
            reader.setCancelHandler { client.cancel() }
            reader.resume()
        } catch { DispatchQueue.main.async { [weak self] in if self != nil { deliver(nil) } } }
    }
    deinit { source?.cancel() }
}

/// Owned by the host's workspace. The host remains responsible for session identities
/// and decides which panes are actually visible, including docked layouts.
@MainActor public final class SessionActivityFeed {
    public private(set) var values = [UUID: SessionActivity]()
    public var changed: (() -> Void)?
    public private(set) var hidden = Set<UUID>()
    public var background: Set<UUID> { hidden.filter { values[$0]?.live == true } }
    private var subscriptions = [UUID: ActivitySubscription]()
    private var reminders = [UUID: Task<Void, Never>]()
    private var reminded = Set<UUID>()
    private var acknowledged = Set<UUID>()
    private var waiting = Set<UUID>()
    private let delay: (Int) async throws -> Void
    private let defaults: UserDefaults
    private var preferences: AnyCancellable?
    private let send: (UUID, String) -> Void

    public init(
        defaults: UserDefaults = .standard,
        delay: @escaping (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0 * 60)) },
        notify: ((UUID, String) -> Void)? = nil
    ) {
        self.delay = delay
        self.defaults = defaults
        send =
            notify ?? { id, message in
                guard Bundle.main.bundleIdentifier != nil else { return }
                let content = UNMutableNotificationContent()
                content.title = "Background terminal"
                content.body = message
                UNUserNotificationCenter.current().add(
                    UNNotificationRequest(
                        identifier: "terminal-attention-" + id.uuidString, content: content, trigger: nil))
            }
        preferences = NotificationCenter.default.publisher(
            for: UserDefaults.didChangeNotification, object: defaults
        )
        .map { _ in
            [
                defaults.integer(forKey: SessionCloseChoice.minutes),
                defaults.bool(forKey: SessionCloseChoice.notify) ? 1 : 0,
                defaults.bool(forKey: SessionCloseChoice.badge) ? 1 : 0,
                defaults.bool(forKey: SessionCloseChoice.count) ? 1 : 0,
            ]
        }
        .removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            self.reminders.values.forEach { $0.cancel() }
            self.reminders.removeAll()
            self.updateReminders()
            self.changed?()
        }
    }

    public static func observeVisibility(_ refresh: @escaping () -> Void) -> AnyCancellable {
        let names = [
            NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
            NSWindow.didBecomeKeyNotification, NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
        ]
        return Publishers.MergeMany(names.map { NotificationCenter.default.publisher(for: $0) })
            .debounce(for: .milliseconds(60), scheduler: DispatchQueue.main).sink { _ in refresh() }
    }

    public func observe(_ record: TerminalRecord) {
        let id = record.id
        guard subscriptions[id]?.record != record else { return }
        forget(id)
        let watch = ActivitySubscription(record)
        subscriptions[id] = watch
        watch.start { [weak self, weak watch] packet in
            guard let self, let watch, self.subscriptions[id] === watch else { return }
            if let value = packet?.sessionActivity {
                self.receive(id, value)
            } else if packet?.kind == "exit" {
                var value = SessionActivity(record.directSSH != nil ? .disconnected : .stopped, live: false)
                if record.startupCommand != nil { value.exitCode = packet.flatMap { Int($0.value) } }
                self.subscriptions[id] = nil
                self.receive(id, value)
            } else if packet == nil || packet?.kind == "snapshot" {
                if packet == nil { self.subscriptions[id] = nil }
                self.receive(id, SessionActivity(.unknown, live: packet?.status == "Running"))
            }
        }
    }

    public func observes(_ record: TerminalRecord) -> Bool {
        subscriptions[record.id]?.record == record
    }

    // The agent belongs to the app. Its decision can coexist with a running command.
    public func activity(for id: UUID) -> SessionActivity? {
        guard let value = values[id], value.live, !value.sensitive, waiting.contains(id) else { return values[id] }
        return SessionActivity(.input)
    }

    public func setNeedsInput(_ needsInput: Bool, for id: UUID) {
        guard waiting.contains(id) != needsInput else { return }
        if needsInput { waiting.insert(id) } else { waiting.remove(id) }
        acknowledged.remove(id)
        if needsInput, hidden.contains(id), activity(for: id)?.kind == .input,
            defaults.bool(forKey: SessionCloseChoice.notify)
        {
            send(id, "A terminal agent needs your input.")
        }
        changed?()
    }

    /// Hosts already observing SSH state can forward the optional summary on the same socket.
    public func receive(_ id: UUID, _ value: SessionActivity) {
        let old = values[id]
        guard value != old else { return }
        values[id] = value
        if !value.live { waiting.remove(id) }
        if old?.kind != value.kind || old?.exitCode != value.exitCode {
            acknowledged.remove(id)
            reminded.remove(id)
        }
        if hidden.contains(id), old != nil, value.attention, !value.sensitive, old?.attention != true,
            defaults.bool(forKey: SessionCloseChoice.notify)
        {
            send(id, value.failed ? "A command failed." : "A session needs attention.")
        }
        updateReminders()
        changed?()
    }

    public func forget(_ id: UUID) {
        subscriptions[id] = nil
        waiting.remove(id)
        reminders.removeValue(forKey: id)?.cancel()
        reminded.remove(id)
        acknowledged.remove(id)
        if values.removeValue(forKey: id) != nil { changed?() }
    }

    public func setHidden(_ ids: Set<UUID>) {
        guard hidden != ids else { return }
        hidden = ids
        updateReminders()
        changed?()
    }
    public func acknowledge(_ id: UUID) {
        if activity(for: id)?.attention == true, acknowledged.insert(id).inserted {
            updateReminders()
            changed?()
        }
    }
    public var attention: Set<UUID> {
        background.filter { activity(for: $0)?.attention == true && !acknowledged.contains($0) }
    }
    public func updateDockBadge() {
        let count = attention.count
        NSApp?.dockTile.badgeLabel =
            defaults.bool(forKey: SessionCloseChoice.badge) && count > 0 ? String(count) : nil
    }

    private func updateReminders() {
        let minutes = defaults.object(forKey: SessionCloseChoice.minutes) as? Int ?? 5
        let eligible = Set(hidden.filter { values[$0]?.sensitive == true && !acknowledged.contains($0) })
        for id in reminders.keys where !eligible.contains(id) { reminders.removeValue(forKey: id)?.cancel() }
        reminded.formIntersection(eligible)
        guard minutes > 0, defaults.bool(forKey: SessionCloseChoice.notify) else { return }
        for id in eligible where reminders[id] == nil && !reminded.contains(id) {
            reminders[id] = Task { [weak self, delay] in
                do { try await delay(min(minutes, 1440)) } catch { return }
                guard let self, !Task.isCancelled, self.hidden.contains(id), !self.acknowledged.contains(id),
                    self.values[id]?.sensitive == true,
                    self.defaults.bool(forKey: SessionCloseChoice.notify)
                else { return }
                self.reminders[id] = nil
                self.reminded.insert(id)
                self.send(id, "A session may be waiting for sign-in. Open the terminal to review it.")
            }
        }
    }
    deinit { reminders.values.forEach { $0.cancel() } }
}
