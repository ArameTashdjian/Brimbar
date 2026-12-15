import IOKit.pwr_mgt

/// Stops the display and Mac from sleeping while on.
final class KeepAwake {
    private var assertion: IOPMAssertionID = 0
    private var isActive = false

    func start() {
        guard !isActive else { return }
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Brimbar keep awake" as CFString,
            &assertion
        )
        isActive = result == kIOReturnSuccess
    }

    func stop() {
        guard isActive else { return }
        IOPMAssertionRelease(assertion)
        isActive = false
    }
}
