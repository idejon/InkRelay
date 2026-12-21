import Foundation

/// Preferences that stay in memory. A suite created with `UserDefaults(suiteName:)`
/// leaves a file in ~/Library/Preferences for every test that writes a value,
/// even after `removePersistentDomain(forName:)`. Every read and write of a
/// key is answered here. Calls that name a whole domain are not, and no test
/// makes one.
final class ScratchDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values = [String: Any]()
    private var registered = [String: Any]()

    init() { super.init(suiteName: nil)! }

    private func read(_ key: String) -> Any? { lock.withLock { values[key] ?? registered[key] } }
    private func write(_ value: Any?, _ key: String) { lock.withLock { values[key] = value } }
    private func number(_ key: String) -> NSNumber? { read(key) as? NSNumber }

    override func object(forKey defaultName: String) -> Any? { read(defaultName) }
    override func string(forKey defaultName: String) -> String? { read(defaultName) as? String }
    override func array(forKey defaultName: String) -> [Any]? { read(defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? {
        read(defaultName) as? [String: Any]
    }
    override func data(forKey defaultName: String) -> Data? { read(defaultName) as? Data }
    override func stringArray(forKey defaultName: String) -> [String]? { read(defaultName) as? [String] }
    override func integer(forKey defaultName: String) -> Int { number(defaultName)?.intValue ?? 0 }
    override func float(forKey defaultName: String) -> Float { number(defaultName)?.floatValue ?? 0 }
    override func double(forKey defaultName: String) -> Double { number(defaultName)?.doubleValue ?? 0 }
    override func bool(forKey defaultName: String) -> Bool { number(defaultName)?.boolValue ?? false }
    override func url(forKey defaultName: String) -> URL? { read(defaultName) as? URL }

    override func set(_ value: Any?, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Int, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Float, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Double, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ value: Bool, forKey defaultName: String) { write(value, defaultName) }
    override func set(_ url: URL?, forKey defaultName: String) { write(url, defaultName) }
    override func removeObject(forKey defaultName: String) { write(nil, defaultName) }

    override func register(defaults registrationDictionary: [String: Any]) {
        lock.withLock { registered.merge(registrationDictionary) { _, new in new } }
    }
    override func dictionaryRepresentation() -> [String: Any] {
        lock.withLock { registered.merging(values) { _, new in new } }
    }
    override func synchronize() -> Bool { true }
}
