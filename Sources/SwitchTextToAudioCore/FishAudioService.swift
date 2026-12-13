import Foundation
import Security

public enum FishAudioCredentialStore {
    private static var service: String {
        (Bundle.main.bundleIdentifier ?? "com.example.switchtexttoaudio") + ".fish-audio"
    }

    public static func loadAPIKey() throws -> String? {
        try loadValue(for: "api-key")
    }

    public static func saveAPIKey(_ key: String) throws {
        try saveValue(key, for: "api-key")
    }

    public static func loadVoiceModelID() throws -> String? {
        try loadValue(for: "voice-model-id")
    }

    public static func saveVoiceModelID(_ voiceModelID: String) throws {
        try saveValue(voiceModelID, for: "voice-model-id")
    }

    private static func loadValue(for account: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess,
              let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw FishAudioCredentialError.keychainStatus(status)
        }
        return key
    }

    private static func saveValue(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw FishAudioCredentialError.keychainStatus(updateStatus)
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw FishAudioCredentialError.keychainStatus(addStatus)
        }
    }
}

public enum FishAudioCredentialError: LocalizedError {
    case keychainStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .keychainStatus(let status):
            "無法存取 macOS Keychain（錯誤碼 \(status)）"
        }
    }
}

public enum FishAudioTTSError: LocalizedError {
    case invalidResponse
    case requestFailed(statusCode: Int, message: String)
    case emptyAudio

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "Fish Audio 回傳了無效回應"
        case .requestFailed(let statusCode, let message):
            "Fish Audio API 錯誤（\(statusCode)）：\(message)"
        case .emptyAudio:
            "Fish Audio 沒有回傳語音資料"
        }
    }
}

public struct FishAudioTTSClient: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func synthesize(
        text: String,
        referenceID: String,
        apiKey: String,
        speed: Double
    ) async throws -> Data {
        var request = try makeRequest(
            text: text,
            referenceID: referenceID,
            apiKey: apiKey,
            speed: speed
        )
        request.timeoutInterval = 30

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw FishAudioTTSError.invalidResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            let errorBody = try? JSONDecoder().decode(FishAudioErrorResponse.self, from: data)
            throw FishAudioTTSError.requestFailed(
                statusCode: response.statusCode,
                message: errorBody?.message ?? "請檢查 API key、voice model ID 與網路連線"
            )
        }
        guard !data.isEmpty else {
            throw FishAudioTTSError.emptyAudio
        }
        return data
    }

    func makeRequest(
        text: String,
        referenceID: String,
        apiKey: String,
        speed: Double
    ) throws -> URLRequest {
        guard let url = URL(string: "https://api.fish.audio/v1/tts") else {
            throw FishAudioTTSError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue("s3-pro-free", forHTTPHeaderField: "model")
        request.httpBody = try JSONEncoder().encode(
            FishAudioTTSRequest(
                text: text,
                referenceID: referenceID,
                prosody: FishAudioProsody(speed: min(max(speed, 0.5), 2.0))
            )
        )
        return request
    }
}

private struct FishAudioTTSRequest: Encodable {
    let text: String
    let referenceID: String
    let format = "mp3"
    let prosody: FishAudioProsody

    enum CodingKeys: String, CodingKey {
        case text
        case referenceID = "reference_id"
        case format
        case prosody
    }
}

private struct FishAudioProsody: Encodable {
    let speed: Double
}

private struct FishAudioErrorResponse: Decodable {
    let message: String?
}
