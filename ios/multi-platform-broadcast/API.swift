import CryptoKit
import Foundation
import UIKit

enum APIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m } else { return nil } }
}

struct OutgoingImage: Encodable {
    let ext: String
    let data: String   // base64
}

/// talks to the receiver on the mac. every request is signed with the device key.
struct API {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static var deviceID: String? {
        get { UserDefaults.standard.string(forKey: "deviceID") }
        set { UserDefaults.standard.set(newValue, forKey: "deviceID") }
    }

    private struct PairRequest: Encodable { let code: String; let publicKey: String; let name: String }
    private struct PairResponse: Decodable { let device: String; let recipients: [String]; let photoOnly: [String]? }
    private struct RecipientsResponse: Decodable { let recipients: [String]; let photoOnly: [String]? }
    private struct SendRequest: Encodable { let to: String; let images: [OutgoingImage] }   // images only, no text field
    private struct ErrorResponse: Decodable { let error: String }

    static func pair(code: String) async throws -> [String] {
        let key = try DeviceKey.loadOrCreate()
        let body = try JSONEncoder().encode(PairRequest(code: code, publicKey: key.publicKeyBase64, name: await UIDevice.current.name))
        let data = try await request("POST", "/pair", body: body, key: key, device: "")
        let response = try JSONDecoder().decode(PairResponse.self, from: data)
        UserDefaults.standard.set(response.photoOnly ?? [], forKey: "photoOnly")
        deviceID = response.device
        return response.recipients
    }

    /// names, plus the subset that only accepts photos (wechat: text is never sent there)
    static func recipients() async throws -> (names: [String], photoOnly: [String]) {
        let data = try await signed("GET", "/recipients", body: nil)
        let response = try JSONDecoder().decode(RecipientsResponse.self, from: data)
        return (response.recipients, response.photoOnly ?? [])
    }

    static func send(to: String, images: [OutgoingImage]) async throws {
        let body = try JSONEncoder().encode(SendRequest(to: to, images: images))
        _ = try await signed("POST", "/send", body: body)
    }

    private static func signed(_ method: String, _ path: String, body: Data?) async throws -> Data {
        guard let device = deviceID else { throw APIError.message("not paired") }
        return try await request(method, path, body: body, key: try DeviceKey.loadOrCreate(), device: device)
    }

    private static func request(_ method: String, _ path: String, body: Data?, key: DeviceKey, device: String) async throws -> Data {
        let payload = body ?? Data()
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        var random = [UInt8](repeating: 0, count: 18)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw APIError.message("couldn't make a nonce") }
        let nonce = Data(random).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let bodyHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let canonical = ["multi-platform-broadcast-v1", method, path, timestamp, nonce, bodyHash].joined(separator: "\n")

        var req = URLRequest(url: Config.baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(device, forHTTPHeaderField: "X-Device")
        req.setValue(timestamp, forHTTPHeaderField: "X-Timestamp")
        req.setValue(nonce, forHTTPHeaderField: "X-Nonce")
        req.setValue(bodyHash, forHTTPHeaderField: "X-Body-SHA256")
        req.setValue(try key.sign(canonical), forHTTPHeaderField: "X-Signature")

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw APIError.message("can't reach the mac. is tailscale on, and is the mac awake?")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.message("bad response") }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { throw APIError.message("the mac rejected this phone. pair again from settings") }
            let reason = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error ?? "error \(http.statusCode)"
            throw APIError.message(reason)
        }
        return data
    }
}
