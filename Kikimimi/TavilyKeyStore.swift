import Foundation
import Security

enum TavilyKeyStore {
    private static var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "jp.ryomaholiday.kikimimi",
            kSecAttrAccount as String: "tavily-api-key"
        ]
    }

    static func read() throws -> String? {
        var query = item
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = value as? Data, let key = String(data: data, encoding: .utf8)
        else { throw KeyError.storage }
        return key
    }

    static func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 250,
              trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else { throw KeyError.format }

        let data = Data(trimmed.utf8)
        let updated = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecItemNotFound {
            var new = item
            new[kSecValueData as String] = data
            new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            try check(SecItemAdd(new as CFDictionary, nil))
        } else {
            try check(updated)
        }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeyError.storage }
    }

    private enum KeyError: LocalizedError {
        case format, storage

        var errorDescription: String? {
            switch self {
            case .format: "TavilyのAPIキーを入力してください。"
            case .storage: "APIキーの保存先にアクセスできませんでした。"
            }
        }
    }
}
