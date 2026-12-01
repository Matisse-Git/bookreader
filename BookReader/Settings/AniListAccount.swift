import Foundation
import Observation
import Security

/// Small wrapper around the keychain for the AniList token and server passwords.
enum Keychain {
    private static let service = "io.github.matisse-git.bookreader"

    static func set(_ value: String?, for key: String) {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
        SecItemDelete(base as CFDictionary)
        guard let value else { return }
        var add = base
        add[kSecValueData] = Data(value.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key,
                                      kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// The connected AniList account. Sign-in uses AniList's implicit grant: no client secret,
/// which matters because the app's code is public.
@MainActor
@Observable
final class AniListAccount {
    private(set) var token: String?
    var viewer: AniListViewer?
    var lastError: String?
    /// Told when the sign-in changes, so a paired Home Server can keep the list up to date.
    @ObservationIgnored var onTokenChange: ((String?) -> Void)?

    init() {
        token = AppEnvironment.isDemo ? nil : Keychain.get("anilist.token")
        if let data = UserDefaults.standard.data(forKey: "anilist.viewer") {
            viewer = try? JSONDecoder().decode(AniListViewer.self, from: data)
        }
    }

    var isConnected: Bool { token != nil }

    /// Set at build time from the ANILIST_CLIENT_ID build setting (a GitHub Actions variable).
    var clientID: String {
        let value = Bundle.main.object(forInfoDictionaryKey: "AniListClientID") as? String ?? ""
        return value.hasPrefix("$(") ? "" : value
    }

    var isConfigured: Bool { !clientID.isEmpty }

    var authorizeURL: URL? {
        guard isConfigured else { return nil }
        return URL(string: "https://anilist.co/api/v2/oauth/authorize?client_id=\(clientID)&response_type=token")
    }

    /// bookreader://anilist#access_token=…&token_type=Bearer&expires_in=…
    func handleRedirect(_ url: URL) {
        let fragment = url.fragment ?? url.query ?? ""
        var values: [String: String] = [:]
        for pair in fragment.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { values[kv[0]] = kv[1].removingPercentEncoding ?? kv[1] }
        }
        guard let access = values["access_token"] else {
            lastError = values["error_description"]?.replacingOccurrences(of: "+", with: " ") ?? "AniList didn’t sign you in"
            return
        }
        token = access
        Keychain.set(access, for: "anilist.token")
        onTokenChange?(access)
        lastError = nil
        Task { await loadViewer() }
    }

    func loadViewer() async {
        guard let token else { return }
        do {
            let v = try await AniListClient.shared.viewer(token: token)
            viewer = v
            UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: "anilist.viewer")
        } catch AniListError.notSignedIn {
            disconnect()
            lastError = "Your AniList sign-in expired. Connect again."
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription
        }
    }

    func disconnect() {
        if token != nil { onTokenChange?(nil) }
        token = nil
        viewer = nil
        Keychain.set(nil, for: "anilist.token")
        UserDefaults.standard.removeObject(forKey: "anilist.viewer")
    }
}
