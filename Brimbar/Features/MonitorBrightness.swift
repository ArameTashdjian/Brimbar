import AppKit
import IOKit

/// Brightness for external monitors. Each monitor gets the best method it supports:
/// 1. Apple monitors: macOS's own brightness call, like the built-in screen.
/// 2. Most others: DDC/CI over the cable (Apple Silicon).
/// 3. Anything else: software dimming with gamma.
@Observable
final class MonitorBrightness {
    struct Screen: Identifiable, Equatable {
        enum Method: Equatable {
            case native, ddc, software
        }

        let id: CGDirectDisplayID
        let name: String
        let method: Method
        /// 0...1
        var level: Double
    }

    private(set) var screens: [Screen] = []

    @ObservationIgnored private var ddcServices: [CGDirectDisplayID: DDC.Service] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private let writers = DDCWriters()
    @ObservationIgnored var dimmer: Dimmer?

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        scan()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        scanTask?.cancel()
        // Undo software dimming; DDC monitors keep their own setting.
        for screen in screens where screen.method == .software { dimmer?.setLevel(1, for: screen.id) }
        screens = []
        ddcServices = [:]
    }

    #if DEBUG
    func preview(_ screens: [Screen]) { self.screens = screens }
    #endif

    /// The external screen under the pointer, if Brimbar can control it.
    var screenUnderPointer: Screen? {
        let mouse = NSEvent.mouseLocation
        guard let id = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.displayID else { return nil }
        return screens.first { $0.id == id }
    }

    func set(_ level: Double, for id: CGDirectDisplayID) {
        guard let index = screens.firstIndex(where: { $0.id == id }) else { return }
        let level = min(max(level, 0), 1)
        screens[index].level = level
        UserDefaults.standard.set(level, forKey: Self.savedKey(id))
        switch screens[index].method {
        case .native:
            SystemBrightness.setBrightness(Float(level), for: id)
        case .ddc:
            guard let service = ddcServices[id] else { return }
            writers.write(level, to: service, display: id)
        case .software:
            // Keep a little light so the screen never goes fully black.
            dimmer?.setLevel(0.1 + 0.9 * level, for: id)
        }
    }

    /// One brightness key step. Returns the new level.
    @discardableResult
    func step(_ id: CGDirectDisplayID, by delta: Double) -> Double? {
        guard let screen = screens.first(where: { $0.id == id }) else { return nil }
        let steps = (screen.level / abs(delta)).rounded()
        let new = min(max((steps + (delta > 0 ? 1 : -1)) * abs(delta), 0), 1)
        set(new, for: id)
        return new
    }

    // MARK: Finding monitors

    private func scan() {
        scanTask?.cancel()
        let externals = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, String)? in
            guard let id = screen.displayID, CGDisplayIsBuiltin(id) == 0 else { return nil }
            return (id, screen.localizedName)
        }
        scanTask = Task {
            // Talking to monitors is slow; do it off the main thread.
            let found = await Task.detached { MonitorBrightness.probe(externals) }.value
            guard !Task.isCancelled else { return }
            apply(found)
        }
    }

    private func apply(_ found: [Probe]) {
        // Screens that left: drop their software dimming.
        let ids = Set(found.map(\.id))
        for old in screens where old.method == .software && !ids.contains(old.id) {
            dimmer?.setLevel(1, for: old.id)
        }
        ddcServices = Dictionary(found.compactMap { probe in probe.ddc.map { (probe.id, $0) } }, uniquingKeysWith: { a, _ in a })
        screens = found.map { probe in
            let saved = UserDefaults.standard.object(forKey: Self.savedKey(probe.id)) as? Double
            let level = probe.level ?? saved ?? 1
            return Screen(id: probe.id, name: probe.name, method: probe.method, level: level)
        }
        // Put software dimming back where it was.
        for screen in screens where screen.method == .software {
            dimmer?.setLevel(0.1 + 0.9 * screen.level, for: screen.id)
        }
    }

    struct Probe: Sendable {
        let id: CGDirectDisplayID
        let name: String
        let method: Screen.Method
        let level: Double?
        let ddc: DDC.Service?
    }

    nonisolated static func probe(_ externals: [(CGDirectDisplayID, String)]) -> [Probe] {
        let services = DDC.matchServices(to: externals.map(\.0))
        return externals.map { id, name in
            if let level = SystemBrightness.brightness(of: id) {
                return Probe(id: id, name: name, method: .native, level: Double(level), ddc: nil)
            }
            if let service = services[id], let reading = DDC.read(service, code: DDC.brightness), reading.max > 0 {
                return Probe(id: id, name: name, method: .ddc,
                             level: Double(reading.current) / Double(reading.max), ddc: service)
            }
            return Probe(id: id, name: name, method: .software, level: nil, ddc: nil)
        }
    }

    /// Saved per monitor, so a software-dimmed screen comes back at the same level.
    private static func savedKey(_ id: CGDirectDisplayID) -> String {
        let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
        let text = uuid.flatMap { CFUUIDCreateString(nil, $0) as String? } ?? "\(id)"
        return "monitorLevel.\(text)"
    }
}

/// Sends DDC writes on a background queue, one monitor at a time.
/// While a write is busy, newer values replace older ones, so dragging a slider stays smooth.
nonisolated final class DDCWriters: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.brimbar.ddc")
    private let lock = NSLock()
    private var pending: [CGDirectDisplayID: Double] = [:]
    private var busy: Set<CGDirectDisplayID> = []

    func write(_ level: Double, to service: DDC.Service, display: CGDirectDisplayID) {
        lock.lock()
        pending[display] = level
        let start = !busy.contains(display)
        if start { busy.insert(display) }
        lock.unlock()
        guard start else { return }
        queue.async { self.drain(service, display) }
    }

    private func drain(_ service: DDC.Service, _ display: CGDirectDisplayID) {
        while true {
            lock.lock()
            guard let level = pending.removeValue(forKey: display) else {
                busy.remove(display)
                lock.unlock()
                return
            }
            lock.unlock()
            let max = service.maxBrightness
            _ = DDC.write(service, code: DDC.brightness, value: UInt16((level * Double(max)).rounded()))
        }
    }
}

// MARK: DDC/CI

/// Talks to monitors over the video cable with DDC/CI, through the display's AV service
/// (Apple Silicon only). The way to find and match the services follows MonitorControl
/// (github.com/MonitorControl/MonitorControl, MIT License).
nonisolated enum DDC {
    static let brightness: UInt8 = 0x10
    private static let address: UInt32 = 0x37
    private static let dataAddress: UInt8 = 0x51

    final class Service: @unchecked Sendable {
        let av: CFTypeRef
        /// The monitor's highest brightness value, read once.
        var maxBrightness: UInt16 = 100

        init(_ av: CFTypeRef) { self.av = av }
    }

    // Private IOKit functions, looked up at run time.
    private typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias I2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias InfoFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    nonisolated(unsafe) private static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
    private static let create = iokit.flatMap { dlsym($0, "IOAVServiceCreateWithService") }.map { unsafeBitCast($0, to: CreateFn.self) }
    private static let writeI2C = iokit.flatMap { dlsym($0, "IOAVServiceWriteI2C") }.map { unsafeBitCast($0, to: I2CFn.self) }
    private static let readI2C = iokit.flatMap { dlsym($0, "IOAVServiceReadI2C") }.map { unsafeBitCast($0, to: I2CFn.self) }
    nonisolated(unsafe) private static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY)
    private static let displayInfo = coreDisplay.flatMap { dlsym($0, "CoreDisplay_DisplayCreateInfoDictionary") }.map { unsafeBitCast($0, to: InfoFn.self) }

    /// DDC/CI packet: length byte, the bytes to send, then an XOR checksum.
    /// One byte to send is a read request (opcode 0x01); three are a write (opcode 0x03).
    static func packet(_ send: [UInt8]) -> [UInt8] {
        var packet: [UInt8] = [0x80 | UInt8(send.count + 1), UInt8(send.count)] + send
        var check: UInt8 = send.count == 1 ? UInt8(address << 1) : UInt8(address << 1) ^ dataAddress
        for byte in packet { check ^= byte }
        packet.append(check)
        return packet
    }

    static func write(_ service: Service, code: UInt8, value: UInt16) -> Bool {
        var reply: [UInt8] = []
        return talk(service, send: [code, UInt8(value >> 8), UInt8(value & 0xFF)], reply: &reply)
    }

    static func read(_ service: Service, code: UInt8) -> (current: UInt16, max: UInt16)? {
        var reply = [UInt8](repeating: 0, count: 11)
        guard talk(service, send: [code], reply: &reply) else { return nil }
        let max = UInt16(reply[6]) << 8 | UInt16(reply[7])
        let current = UInt16(reply[8]) << 8 | UInt16(reply[9])
        if code == brightness, max > 0 { service.maxBrightness = max }
        return (current, max)
    }

    /// Writes (twice, as many monitors need), waits, then reads a reply if one is expected.
    /// Retries a few times; monitors are often slow or busy.
    private static func talk(_ service: Service, send: [UInt8], reply: inout [UInt8]) -> Bool {
        guard let writeI2C, let readI2C else { return false }
        var packet = packet(send)
        for _ in 0..<5 {
            var ok = false
            for _ in 0..<2 {
                usleep(10_000)
                ok = writeI2C(service.av, address, UInt32(dataAddress), &packet, UInt32(packet.count)) == kIOReturnSuccess
            }
            if !reply.isEmpty {
                usleep(50_000)
                if readI2C(service.av, address, 0, &reply, UInt32(reply.count)) == kIOReturnSuccess {
                    ok = checksumOK(reply)
                } else {
                    ok = false
                }
            }
            if ok { return true }
            usleep(20_000)
        }
        return false
    }

    static func checksumOK(_ reply: [UInt8]) -> Bool {
        guard reply.count >= 2 else { return false }
        var check: UInt8 = 0x50
        for byte in reply.dropLast() { check ^= byte }
        return check == reply.last
    }

    // MARK: Matching services to screens

    struct Candidate {
        var location = ""
        var edidUUID = ""
        var productName = ""
        var serial: Int64 = 0
        var order = 0
        var service: Service?
    }

    /// Walks the IORegistry: each framebuffer is followed by its AV service proxy.
    static func candidates() -> [Candidate] {
        guard create != nil else { return [] }
        var found: [Candidate] = []
        var iterator = io_iterator_t()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var current = Candidate()
        var order = 0
        var name = [CChar](repeating: 0, count: 128)
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            guard IORegistryEntryGetName(entry, &name) == KERN_SUCCESS else { continue }
            let entryName = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            if entryName.contains("AppleCLCD2") || entryName.contains("IOMobileFramebufferShim") {
                order += 1
                current = Candidate(order: order)
                current.edidUUID = property(entry, "EDID UUID") as? String ?? ""
                var path = [CChar](repeating: 0, count: 512)
                if IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS {
                    current.location = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                }
                if let attributes = property(entry, "DisplayAttributes") as? [String: Any],
                   let product = attributes["ProductAttributes"] as? [String: Any] {
                    current.productName = product["ProductName"] as? String ?? ""
                    current.serial = (product["SerialNumber"] as? NSNumber)?.int64Value ?? 0
                }
            } else if entryName.contains("DCPAVServiceProxy") {
                guard property(entry, "Location") as? String == "External",
                      let av = create?(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
                var candidate = current
                candidate.service = Service(av)
                found.append(candidate)
            }
        }
        return found
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively))?.takeRetainedValue()
    }

    /// What macOS knows about a screen, for matching.
    struct ScreenInfo {
        var location = ""
        var vendor: Int64 = 0
        var product: Int64 = 0
        var name = ""
        var serial: Int64 = 0
    }

    static func info(_ id: CGDirectDisplayID) -> ScreenInfo {
        var info = ScreenInfo()
        guard let dict = displayInfo?(id)?.takeRetainedValue() as? [String: Any] else { return info }
        info.location = dict["IODisplayLocation"] as? String ?? ""
        info.vendor = (dict["DisplayVendorID"] as? NSNumber)?.int64Value ?? 0
        info.product = (dict["DisplayProductID"] as? NSNumber)?.int64Value ?? 0
        info.serial = (dict["DisplaySerialNumber"] as? NSNumber)?.int64Value ?? 0
        if let names = dict["DisplayProductName"] as? [String: String] {
            info.name = names["en_US"] ?? names.values.first ?? ""
        }
        return info
    }

    /// Higher is a better match. The registry path is decisive; the rest breaks ties.
    static func score(_ screen: ScreenInfo, _ candidate: Candidate) -> Int {
        var score = 0
        if !screen.location.isEmpty, screen.location == candidate.location { score += 10 }
        let uuid = candidate.edidUUID.uppercased()
        let vendor = String(format: "%04X", UInt16(clamping: screen.vendor))
        if screen.vendor != 0, uuid.hasPrefix(vendor) { score += 1 }
        let product = UInt16(clamping: screen.product)
        let productHex = String(format: "%02X%02X", product & 0xFF, product >> 8) // Stored low byte first.
        if screen.product != 0, uuid.count >= 8, uuid.dropFirst(4).prefix(4) == productHex { score += 1 }
        if !screen.name.isEmpty, screen.name.lowercased() == candidate.productName.lowercased() { score += 1 }
        if screen.serial != 0, screen.serial == candidate.serial { score += 1 }
        return score
    }

    /// Pairs each screen with its best service, best matches first, each used once.
    static func matchServices(to ids: [CGDirectDisplayID]) -> [CGDirectDisplayID: Service] {
        let candidates = candidates()
        guard !candidates.isEmpty else { return [:] }
        let infos = Dictionary(uniqueKeysWithValues: ids.map { ($0, info($0)) })
        var pairs: [(score: Int, id: CGDirectDisplayID, index: Int)] = []
        for id in ids {
            for (index, candidate) in candidates.enumerated() {
                let score = score(infos[id]!, candidate)
                if score > 0 { pairs.append((score, id, index)) }
            }
        }
        var result: [CGDirectDisplayID: Service] = [:]
        var used: Set<Int> = []
        for pair in pairs.sorted(by: { $0.score > $1.score })
        where result[pair.id] == nil && !used.contains(pair.index) {
            result[pair.id] = candidates[pair.index].service
            used.insert(pair.index)
        }
        return result
    }
}
