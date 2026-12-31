import Foundation
import Combine

/// Shared by the main window and Settings for the lifetime of one app.
@MainActor
final class UnitPreferences: ObservableObject {
    private static let key = "numberUnits"
    private let defaults: UserDefaults

    @Published var units: NumberUnits {
        didSet {
            if units != oldValue {
                defaults.set(units.rawValue, forKey: Self.key)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Retain the V1.0 key and values so upgrades and rollbacks agree.
        let saved = defaults.string(forKey: Self.key)
        units = saved.flatMap(NumberUnits.init(rawValue:)) ?? .international
    }
}
