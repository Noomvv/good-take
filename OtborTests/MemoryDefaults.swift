import Foundation

/// Настройки только в памяти: тесты не видят настроек пользователя и не оставляют файлов.
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var store: [String: Any] = [:]
    init() { super.init(suiteName: nil)! }
    override func object(forKey key: String) -> Any? { store[key] }
    override func data(forKey key: String) -> Data? { store[key] as? Data }
    override func bool(forKey key: String) -> Bool { store[key] as? Bool ?? false }
    override func set(_ value: Any?, forKey key: String) { store[key] = value }
    override func set(_ value: Bool, forKey key: String) { store[key] = value }
}
