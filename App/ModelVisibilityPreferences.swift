import Foundation
import Combine

/// The dashboard and Settings share one persisted display preference.
@MainActor
final class ModelVisibilityPreferences: ObservableObject {
    private static let key = "showZeroUsageModels"
    private let defaults: UserDefaults

    @Published var showZeroUsageModels: Bool {
        didSet {
            if showZeroUsageModels != oldValue {
                defaults.set(showZeroUsageModels, forKey: Self.key)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showZeroUsageModels = defaults.bool(forKey: Self.key)
    }
}
