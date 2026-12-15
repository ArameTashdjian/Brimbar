import AppKit
import EventKit
import IOKit.ps

/// Today's events that haven't ended yet.
@Observable
final class TodayCalendar {
    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let color: NSColor
    }

    private(set) var events: [Event] = []
    private(set) var access: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?

    var isAllowed: Bool { access == .fullAccess }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        // Drop events as they end.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        timer?.invalidate()
        timer = nil
        events = []
    }

    #if DEBUG
    func preview(_ events: [Event]) {
        access = .fullAccess
        self.events = events
    }
    #endif

    func requestAccess() {
        if access == .notDetermined {
            Task {
                _ = try? await store.requestFullAccessToEvents()
                reload()
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func reload() {
        access = EKEventStore.authorizationStatus(for: .event)
        guard isAllowed else { events = []; return }
        let now = Date.now
        let calendar = Calendar.current
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let predicate = store.predicateForEvents(withStart: calendar.startOfDay(for: now), end: endOfDay, calendars: nil)
        events = store.events(matching: predicate)
            .filter { $0.endDate > now }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
            .map {
                Event(id: $0.calendarItemIdentifier + "\($0.startDate.timeIntervalSince1970)",
                      title: $0.title ?? "Untitled", start: $0.startDate, end: $0.endDate,
                      isAllDay: $0.isAllDay, color: $0.calendar.color ?? .systemBlue)
            }
    }
}

/// Battery level and charging, read from IOKit. Calls `onPlugChange` when the charger goes in or out.
@Observable
final class Battery {
    private(set) var level: Int?
    private(set) var isCharging = false
    private(set) var isPluggedIn = false
    private(set) var minutesLeft: Int?

    @ObservationIgnored var onPlugChange: (Battery) -> Void = { _ in }
    @ObservationIgnored private var source: CFRunLoopSource?

    var hasBattery: Bool { level != nil }

    func start() {
        guard source == nil else { return }
        read(notify: false)
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let battery = Unmanaged<Battery>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { battery.read(notify: true) }
        }, context)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode) }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
    }

    func read(notify: Bool) {
        let wasPlugged = isPluggedIn
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any],
              desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        else {
            level = nil
            return
        }
        let current = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
        let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
        level = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
        isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
        isPluggedIn = desc[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        let minutes = desc[isCharging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
        minutesLeft = minutes > 0 ? minutes : nil
        if notify && wasPlugged != isPluggedIn { onPlugChange(self) }
    }
}
