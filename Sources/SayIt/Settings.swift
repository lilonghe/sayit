import Foundation
@preconcurrency import Security

enum TranslationChannel: String, CaseIterable, Identifiable {
    case youdao, apple, languageModel

    var id: String { rawValue }
    var title: String {
        switch self {
        case .youdao: return "有道翻译"
        case .apple: return "Apple 翻译"
        case .languageModel: return "自然表达 · 大模型"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var youdaoEnabled = true
    var appleEnabled = false
    var languageModelEnabled = true
    var youdaoAppID = ""
    var baseURL = ""
    var model = ""

    var enabledChannels: [TranslationChannel] {
        TranslationChannel.allCases.filter {
            switch $0 {
            case .youdao: return youdaoEnabled
            case .apple: return appleEnabled
            case .languageModel: return languageModelEnabled
            }
        }
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case youdaoEnabled, appleEnabled, languageModelEnabled, youdaoAppID, baseURL, model
    }

    /// 旧版本没有 Apple 渠道字段，缺失时关闭该渠道并保留原有配置。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        youdaoEnabled = try container.decodeIfPresent(Bool.self, forKey: .youdaoEnabled) ?? true
        appleEnabled = try container.decodeIfPresent(Bool.self, forKey: .appleEnabled) ?? false
        languageModelEnabled = try container.decodeIfPresent(Bool.self, forKey: .languageModelEnabled) ?? true
        youdaoAppID = try container.decodeIfPresent(String.self, forKey: .youdaoAppID) ?? ""
        baseURL = try container.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
    }

    /// 显式编码全部字段，保证后续新增渠道仍可向前兼容读取。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(youdaoEnabled, forKey: .youdaoEnabled)
        try container.encode(appleEnabled, forKey: .appleEnabled)
        try container.encode(languageModelEnabled, forKey: .languageModelEnabled)
        try container.encode(youdaoAppID, forKey: .youdaoAppID)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(model, forKey: .model)
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: "settings")
            }
        }
    }

    /// 只读取非敏感偏好，密钥在用户打开设置或请求翻译时才读取。
    init() {
        if let data = UserDefaults.standard.data(forKey: "settings"),
           let saved = try? JSONDecoder().decode(AppSettings.self, from: data) {
            settings = saved
        } else {
            settings = AppSettings()
        }
    }
}

enum SecretName: String, Sendable {
    case youdaoSecret, modelAPIKey
}

struct SecretDraft {
    var value = ""
    private(set) var savedValue: String?

    /// 每个渠道独立加载；失败时保留未加载状态，避免把空值当作用户删除。
    mutating func load(using read: () throws -> String) throws {
        guard savedValue == nil else { return }
        let secret = try read()
        value = secret
        savedValue = secret
    }

    /// 只写入已经成功加载且发生变化的凭证，失败后保留草稿供重试。
    mutating func save(using write: (String) throws -> Void) throws {
        guard let savedValue else { throw TranslationError.message("请先成功读取该渠道的密钥后再保存。") }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned != savedValue else { return }
        try write(cleaned)
        self.savedValue = cleaned
    }

    /// 后台保存完成后重置草稿，输入框继续显示已验证的当前密钥。
    static func fromLoaded(_ value: String) -> SecretDraft {
        SecretDraft(value: value, savedValue: value)
    }
}

@MainActor
final class PermissionStatus: ObservableObject {
    @Published var granted = false
    @Published var selectionStatus = "等待在其他应用中选择文字。"
}

actor KeychainSession {
    private var cache: [SecretName: String] = [:]

    /// 首次读取在 actor 的串行后台执行，后续请求直接使用本次会话缓存。
    func cached(_ name: SecretName) throws -> String {
        if let value = cache[name] { return value }
        let value = try KeychainStore.read(name)
        cache[name] = value
        return value
    }

    /// 更新或删除凭证成功后同步缓存，失败时保留旧值供用户重试。
    func save(_ value: String, as name: SecretName) throws {
        try KeychainStore.save(value, as: name)
        cache[name] = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum KeychainStore {
    private static let service = "com.llh.sayit"
    private static let session = KeychainSession()

    /// 从会话缓存获取凭证，不会在主线程同步访问钥匙串。
    static func cached(_ name: SecretName) async throws -> String {
        try await session.cached(name)
    }

    /// 在后台更新或删除凭证，成功后同步内存缓存。
    static func saveInBackground(_ value: String, as name: SecretName) async throws {
        try await session.save(value, as: name)
    }

    /// 同步读取只供后台队列调用，避免钥匙串授权提示阻塞主线程。
    fileprivate static func read(_ name: SecretName) throws -> String {
        var query = query(for: name)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw TranslationError.message("无法读取钥匙串（\(status)），请检查钥匙串访问权限。")
        }
        return value
    }

    /// 更新已有凭证或创建记录；空内容表示用户主动删除该密钥。
    fileprivate static func save(_ value: String, as name: SecretName) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = query(for: name)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw TranslationError.message("无法删除钥匙串凭证（\(status)）。")
            }
            return
        }
        let attributes = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query.merging(attributes) { _, new in new }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw TranslationError.message("无法保存钥匙串凭证（\(status)）。")
        }
    }

    /// 用固定服务名和受限枚举生成查询，避免访问其他应用的凭证。
    private static func query(for name: SecretName) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: name.rawValue]
    }

}
