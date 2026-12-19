import SwiftUI

enum Feature: String, CaseIterable, Identifiable {
    case launcher
    case notch
    case clipboardHistory
    case plainTextPaste
    case screenText
    case subzeroDimming
    case monitorBrightness
    case keyboardLight
    case windowSnapping
    case cutPasteFiles
    case newFileInFinder
    case archiveBrowsing
    case appVolume
    case appOutput
    case scrollDirection
    case keepAwake

    var id: String { rawValue }

    var name: String {
        switch self {
        case .launcher: "Launcher"
        case .notch: "Notch"
        case .clipboardHistory: "Clipboard history"
        case .plainTextPaste: "Paste as plain text"
        case .screenText: "Copy text from screen"
        case .subzeroDimming: "Subzero dimming"
        case .monitorBrightness: "Monitor brightness"
        case .keyboardLight: "Keyboard light"
        case .windowSnapping: "Window snapping"
        case .cutPasteFiles: "Cut and paste files"
        case .newFileInFinder: "New file in Finder"
        case .archiveBrowsing: "Archive browsing"
        case .appVolume: "App volume"
        case .appOutput: "Sound output"
        case .scrollDirection: "Mouse scroll direction"
        case .keepAwake: "Keep awake"
        }
    }

    var symbol: String {
        switch self {
        case .launcher: "magnifyingglass"
        case .notch: "rectangle.topthird.inset.filled"
        case .clipboardHistory: "doc.on.clipboard"
        case .plainTextPaste: "textformat"
        case .screenText: "text.viewfinder"
        case .subzeroDimming: "sun.min"
        case .monitorBrightness: "display"
        case .keyboardLight: "light.max"
        case .windowSnapping: "rectangle.split.2x1"
        case .cutPasteFiles: "scissors"
        case .newFileInFinder: "doc.badge.plus"
        case .archiveBrowsing: "archivebox"
        case .appVolume: "speaker.wave.2"
        case .appOutput: "hifispeaker"
        case .scrollDirection: "arrow.up.arrow.down"
        case .keepAwake: "cup.and.saucer"
        }
    }

    /// True once the feature ships.
    var isBuilt: Bool {
        switch self {
        case .notch, .clipboardHistory, .plainTextPaste, .monitorBrightness, .subzeroDimming, .scrollDirection, .keepAwake,
             .windowSnapping, .cutPasteFiles, .newFileInFinder, .archiveBrowsing, .appVolume, .appOutput, .screenText, .keyboardLight, .launcher: true
        }
    }

    var needsAccessibility: Bool {
        switch self {
        case .plainTextPaste, .scrollDirection, .windowSnapping, .cutPasteFiles, .newFileInFinder, .subzeroDimming,
             .keyboardLight: true
        default: false
        }
    }
}

@Observable
final class FeatureStore {
    private static let key = "enabledFeatures"
    private(set) var enabled: Set<Feature>
    @ObservationIgnored var onChange: (Feature, Bool) -> Void = { _, _ in }

    init() {
        let raw = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        enabled = Set(raw.compactMap(Feature.init(rawValue:)))
    }

    func isOn(_ feature: Feature) -> Bool {
        enabled.contains(feature)
    }

    func set(_ feature: Feature, on: Bool) {
        guard on != isOn(feature) else { return }
        if on { enabled.insert(feature) } else { enabled.remove(feature) }
        UserDefaults.standard.set(enabled.map(\.rawValue), forKey: Self.key)
        onChange(feature, on)
    }

    func binding(_ feature: Feature) -> Binding<Bool> {
        Binding(get: { self.isOn(feature) }, set: { self.set(feature, on: $0) })
    }
}
