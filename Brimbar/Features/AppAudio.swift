import AppKit
import CoreAudio
import Synchronization

/// Volume per app and which speaker each app plays on.
///
/// macOS has no setting for this, so for each app with a custom setting Brimbar
/// taps its sound (Core Audio process taps, macOS 14.2+), mutes the original and
/// plays it back itself at the chosen volume on the chosen device.
/// Apps left at full volume on the default device are not touched at all.
@Observable
final class AppAudio {
    struct App: Identifiable, Equatable {
        /// Bundle ID, or the program name for apps without one.
        let id: String
        let name: String
        let pid: pid_t
        var processes: [AudioObjectID]
        var isPlaying: Bool
    }

    struct Route: Codable, Equatable {
        var volume: Double = 1
        var muted = false
        /// nil follows the system output.
        var deviceUID: String?

        var isDefault: Bool { volume >= 0.995 && !muted && deviceUID == nil }
        var gain: Float { muted ? 0 : Float(min(max(volume, 0), 1)) }
    }

    private(set) var apps: [App] = []
    private(set) var devices: [AudioDevice] = []
    private(set) var systemOutput: AudioObjectID = 0
    private(set) var routes: [String: Route] = AppAudio.loadRoutes()
    private(set) var canTap = AudioCapture.isGranted
    /// Apps whose tap failed to start; their sound is left alone.
    private(set) var failed: Set<String> = []

    /// Which of the two features are on. Settings for the other are kept but not used.
    @ObservationIgnored private var useVolume = false
    @ObservationIgnored private var useOutput = false
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var taps: [String: AppTap] = [:]
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var listeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    /// Turns the work on or off to match the two feature switches.
    func set(volume: Bool, output: Bool) {
        useVolume = volume
        useOutput = output
        if volume || output {
            start()
            applyRoutes()
        } else {
            stop()
        }
    }

    private func start() {
        guard !isRunning else { return }
        isRunning = true
        listen(kAudioHardwarePropertyProcessObjectList) { $0.refreshApps() }
        listen(kAudioHardwarePropertyDevices) { $0.refreshDevices() }
        listen(kAudioHardwarePropertyDefaultOutputDevice) { $0.refreshDevices() }
        // Playing state has no single notification; a light poll is enough.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.canTap, AudioCapture.isGranted { self.canTap = true }
                self.refreshApps()
            }
        }
        refreshDevices()
    }

    private func stop() {
        guard isRunning else { return }
        isRunning = false
        for (address, block) in listeners {
            var address = address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
        listeners = []
        timer?.invalidate()
        timer = nil
        taps.values.forEach { $0.stop() }
        taps = [:]
        apps = []
    }

    // MARK: Changing things

    func route(for id: String) -> Route { routes[id] ?? Route() }

    func setVolume(_ volume: Double, for id: String) {
        update(id) { $0.volume = volume; if volume > 0.01 { $0.muted = false } }
    }

    func toggleMute(_ id: String) {
        update(id) { $0.muted.toggle() }
    }

    func setDevice(_ uid: String?, for id: String) {
        update(id) { $0.deviceUID = uid }
    }

    func setSystemOutput(_ device: AudioObjectID) {
        var id = device
        var address = AudioObjectPropertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &id)
        // Alerts too, like the Sound settings do.
        address.mSelector = kAudioHardwarePropertyDefaultSystemOutputDevice
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &id)
        refreshDevices()
    }

    func requestAccess() {
        AudioCapture.request { granted in
            if granted { self.canTap = true; self.failed = []; self.applyRoutes() }
            else { AudioCapture.openSettings() }
        }
    }

    private func update(_ id: String, _ change: (inout Route) -> Void) {
        var route = route(for: id)
        change(&route)
        routes[id] = route.isDefault ? nil : route
        UserDefaults.standard.set(try? JSONEncoder().encode(routes), forKey: Self.routesKey)
        failed.remove(id)
        apply(id)
    }

    // MARK: Taps

    private func applyRoutes() {
        let ids = Set(taps.keys).union(apps.map(\.id))
        ids.forEach(apply)
    }

    /// Makes the app's tap match its route: none, a gain change, or a rebuild.
    private func apply(_ id: String) {
        let saved = route(for: id)
        let route = Route(volume: useVolume ? saved.volume : 1, muted: useVolume && saved.muted,
                          deviceUID: useOutput ? saved.deviceUID : nil)
        guard isRunning, canTap, !route.isDefault, !failed.contains(id),
              let app = apps.first(where: { $0.id == id }), !app.processes.isEmpty,
              let output = outputUID(for: route) else {
            taps.removeValue(forKey: id)?.stop()
            return
        }
        if let tap = taps[id], tap.processes == app.processes, tap.outputUID == output {
            tap.gain = route.gain
            return
        }
        taps.removeValue(forKey: id)?.stop()
        do {
            let tap = try AppTap(name: app.name, processes: app.processes, outputUID: output)
            tap.gain = route.gain
            try tap.start()
            taps[id] = tap
        } catch {
            failed.insert(id)
            NSLog("Brimbar: could not tap \(id): \(error)")
        }
    }

    /// The chosen device, or the system output if it's gone or not set.
    private func outputUID(for route: Route) -> String? {
        if let uid = route.deviceUID, devices.contains(where: { $0.uid == uid }) { return uid }
        return devices.first { $0.id == systemOutput }?.uid
    }

    // MARK: Watching Core Audio

    private func listen(_ selector: AudioObjectPropertySelector, _ action: @escaping (AppAudio) -> Void) {
        var address = AudioObjectPropertyAddress(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                action(self)
            }
        }
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        listeners.append((address, block))
    }

    private func refreshDevices() {
        let list = AudioDevice.outputs()
        let current = AudioDevice.systemOutput()
        if list != devices { devices = list }
        if current != systemOutput { systemOutput = current }
        applyRoutes()
    }

    private func refreshApps() {
        let found = AudioProcesses.apps()
        for app in found where app.isPlaying { seen.insert(app.id) }
        // Show apps playing now, ones that played while Brimbar ran, and ones with a setting.
        let shown = found
            .filter { seen.contains($0.id) || routes[$0.id] != nil }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if shown != apps {
            let changed = Set(shown.map(\.id)).union(apps.map(\.id))
            apps = shown
            changed.forEach(apply)
        }
    }

    #if DEBUG
    func preview(apps: [App], devices: [AudioDevice], routes: [String: Route]) {
        self.apps = apps
        self.devices = devices
        self.systemOutput = devices.first?.id ?? 0
        self.routes = routes
        self.canTap = true
    }
    #endif

    private static let routesKey = "appAudioRoutes"

    private static func loadRoutes() -> [String: Route] {
        guard let data = UserDefaults.standard.data(forKey: routesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Route].self, from: data)) ?? [:]
    }
}

// MARK: Devices

nonisolated struct AudioDevice: Identifiable, Hashable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var symbol: String {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
        case kAudioDeviceTransportTypeAirPlay: "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "tv"
        default: "hifispeaker"
        }
    }

    static func outputs() -> [AudioDevice] {
        let ids: [AudioObjectID] = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
        return ids.compactMap { id in
            guard let uid = CA.string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix(AppTap.uidPrefix),
                  CA.size(id, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput) > 0 else { return nil }
            let name = CA.string(id, kAudioObjectPropertyName) ?? uid
            let transport: UInt32 = CA.value(id, kAudioDevicePropertyTransportType) ?? 0
            return AudioDevice(id: id, uid: uid, name: name, transport: transport)
        }
    }

    static func systemOutput() -> AudioObjectID {
        CA.value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) ?? 0
    }
}

// MARK: Processes

nonisolated enum AudioProcesses {
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsible = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: ResponsibleFn.self) }

    /// Audio clients grouped by the app they belong to (a browser and its helpers are one app).
    @MainActor static func apps() -> [AppAudio.App] {
        let ids: [AudioObjectID] = CA.array(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        let me = getpid()
        var grouped: [String: AppAudio.App] = [:]
        for object in ids {
            guard let pid: pid_t = CA.value(object, kAudioProcessPropertyPID), pid != me else { continue }
            let playing = (CA.value(object, kAudioProcessPropertyIsRunningOutput) as UInt32? ?? 0) != 0
            guard let owner = owner(of: pid, bundleID: CA.string(object, kAudioProcessPropertyBundleID)) else { continue }
            if var app = grouped[owner.id] {
                app.processes.append(object)
                app.isPlaying = app.isPlaying || playing
                grouped[owner.id] = app
            } else {
                grouped[owner.id] = AppAudio.App(id: owner.id, name: owner.name, pid: owner.pid,
                                                 processes: [object], isPlaying: playing)
            }
        }
        return grouped.values.map { app in
            var app = app
            app.processes.sort()
            return app
        }
    }

    @MainActor private static func owner(of pid: pid_t, bundleID: String?) -> (id: String, name: String, pid: pid_t)? {
        let top = responsible?(pid) ?? pid
        for candidate in [top, pid] where candidate > 0 {
            if let app = NSRunningApplication(processIdentifier: candidate), let id = app.bundleIdentifier,
               app.activationPolicy != .prohibited || candidate == pid {
                return (id, app.localizedName ?? id, candidate)
            }
        }
        // Helpers named after their app, like com.brave.Browser.helper.
        if let bundleID {
            if let app = NSWorkspace.shared.runningApplications.first(where: {
                guard let id = $0.bundleIdentifier else { return false }
                return bundleID.hasPrefix(id + ".") && $0.activationPolicy == .regular
            }), let id = app.bundleIdentifier {
                return (id, app.localizedName ?? id, app.processIdentifier)
            }
            if !bundleID.isEmpty { return (bundleID, bundleID, pid) }
        }
        // Command-line tools.
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return name.isEmpty ? nil : (name, name, pid)
    }
}

// MARK: One app's tap

/// Taps a set of processes, mutes them, and plays their sound on one device at a set gain.
nonisolated final class AppTap: @unchecked Sendable {
    static let uidPrefix = "app.brimbar.tap."

    enum Failure: Error { case tap(OSStatus), aggregate(OSStatus), ioProc(OSStatus), start(OSStatus) }

    let processes: [AudioObjectID]
    let outputUID: String
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let gainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let peakBits = Atomic<UInt32>(0)
    private let callbacks = Atomic<Int>(0)
    private let queue = DispatchQueue(label: "app.brimbar.tap", qos: .userInteractive)

    var gain: Float {
        get { Float(bitPattern: gainBits.load(ordering: .relaxed)) }
        set { gainBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// Loudest input sample since the last read, and how many audio callbacks ran.
    func takeStats() -> (peak: Float, callbacks: Int) {
        (Float(bitPattern: peakBits.exchange(0, ordering: .relaxed)), callbacks.load(ordering: .relaxed))
    }

    init(name: String, processes: [AudioObjectID], outputUID: String) throws {
        self.processes = processes
        self.outputUID = outputUID

        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.name = "Brimbar: \(name)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw Failure.tap(status) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Brimbar \(name)",
            kAudioAggregateDeviceUIDKey: Self.uidPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID)
        guard status == noErr else { cleanUp(); throw Failure.aggregate(status) }

        // The tap's channels come after any inputs the output device has.
        let tapChannels = Int(CA.value(tapID, kAudioTapPropertyFormat).map { (f: AudioStreamBasicDescription) in f.mChannelsPerFrame } ?? 2)
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { [self] _, input, _, output, _ in
            let peak = AppTap.mix(input: input, output: output, gain: gain, tapChannels: tapChannels)
            if peak > Float(bitPattern: peakBits.load(ordering: .relaxed)) {
                peakBits.store(peak.bitPattern, ordering: .relaxed)
            }
            callbacks.add(1, ordering: .relaxed)
        }
        guard status == noErr else { cleanUp(); throw Failure.ioProc(status) }
    }

    func start() throws {
        let status = AudioDeviceStart(deviceID, procID)
        guard status == noErr else { stop(); throw Failure.start(status) }
    }

    /// Stops playback and removes the tap, which unmutes the app.
    func stop() { cleanUp() }

    deinit { cleanUp() }

    private func cleanUp() {
        if let procID, deviceID != kAudioObjectUnknown {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Copies the last `tapChannels` input channels to every output channel (repeating them
    /// if the output has more), scaled by `gain`. Float32 samples, interleaved or not.
    /// Returns the loudest input sample. Runs on the audio thread: no allocations.
    static func mix(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>,
                    gain: Float, tapChannels: Int) -> Float {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)
        var totalIn = 0
        for buffer in ins { totalIn += Int(buffer.mNumberChannels) }
        let skip = max(totalIn - tapChannels, 0)
        let available = totalIn - skip

        var peak: Float = 0
        var outChannel = 0
        for out in outs {
            guard let outData = out.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let outStride = max(Int(out.mNumberChannels), 1)
            let outFrames = Int(out.mDataByteSize) / 4 / outStride
            for c in 0..<outStride {
                defer { outChannel += 1 }
                // Find the source channel.
                var source: UnsafeMutablePointer<Float>?
                var inStride = 1, inFrames = 0, offset = 0
                if available > 0 {
                    var wanted = skip + outChannel % available
                    for buffer in ins {
                        let channels = Int(buffer.mNumberChannels)
                        if wanted < channels {
                            source = buffer.mData?.assumingMemoryBound(to: Float.self)
                            inStride = max(channels, 1)
                            inFrames = Int(buffer.mDataByteSize) / 4 / inStride
                            offset = wanted
                            break
                        }
                        wanted -= channels
                    }
                }
                let frames = source == nil ? 0 : min(inFrames, outFrames)
                if let source {
                    for f in 0..<frames {
                        let sample = source[f * inStride + offset]
                        let level = abs(sample)
                        if level > peak { peak = level }
                        outData[f * outStride + c] = sample * gain
                    }
                }
                for f in frames..<outFrames { outData[f * outStride + c] = 0 }
            }
        }
        return peak
    }
}

// MARK: Permission

/// "System Audio Recording" permission, needed to tap other apps' sound.
/// Uses the private TCC calls; there is no public way to check it.
nonisolated enum AudioCapture {
    private static var service: CFString { "kTCCServiceAudioCapture" as CFString }
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    nonisolated(unsafe) private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY)
    private static let preflight = tcc.flatMap { dlsym($0, "TCCAccessPreflight") }.map { unsafeBitCast($0, to: PreflightFn.self) }
    private static let requestFn = tcc.flatMap { dlsym($0, "TCCAccessRequest") }.map { unsafeBitCast($0, to: RequestFn.self) }

    /// 0 means allowed.
    static var isGranted: Bool { preflight?(service, nil) == 0 }

    static func request(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let requestFn else { Task { @MainActor in done(false) }; return }
        requestFn(service, nil) { granted in
            Task { @MainActor in done(granted) }
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: Core Audio helpers

nonisolated enum CA {
    static func size(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr ? Int(size) : 0
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(selector)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.load(as: T.self)
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var result: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &result) == noErr else { return nil }
        return result?.takeRetainedValue() as String?
    }

    static func array(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

nonisolated extension AudioObjectPropertyAddress {
    init(_ selector: AudioObjectPropertySelector) {
        self.init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
