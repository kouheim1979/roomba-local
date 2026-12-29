import Foundation
import Security

/// 認証情報の保管庫。
///
/// この端末の中だけに保存し、iCloudキーチェーンやバックアップでは持ち出さない。
/// 初回のロック解除後なら読めるため、Siriショートカットからも使える。
///
/// 読み書きには時間がかかることがあるので、画面の処理とは別の場所で行う。
enum KeychainStore {
    struct Failure: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "不明なエラー"
            return "Keychainを利用できませんでした（\(status)：\(reason)）"
        }
    }

    private static let service = "RoombaLocal.robot"

    private static func query(for id: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: id.uuidString,
            kSecAttrSynchronizable: false
        ]
    }

    @concurrent static func save(_ secret: RobotSecret, for id: UUID) async throws {
        let data = try JSONEncoder().encode(secret)
        let changes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query(for: id) as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query(for: id).merging(changes) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    @concurrent static func load(for id: UUID) async throws -> RobotSecret? {
        var item = query(for: id)
        item[kSecReturnData] = true
        item[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw Failure(status: status)
        }
        return try JSONDecoder().decode(RobotSecret.self, from: data)
    }

    @concurrent static func delete(for id: UUID) async throws {
        let status = SecItemDelete(query(for: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure(status: status)
        }
    }
}
