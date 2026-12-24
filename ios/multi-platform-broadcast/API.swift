import CryptoKit
import Foundation
import UIKit

enum APIError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m } else { return nil } }
}

extension String {
    /// the saved names that are only for testing: listed apart, and not selected unless asked for
    static var testingRecipients: Set<String> { Set(UserDefaults.standard.stringArray(forKey: "testing") ?? []) }

    /// the saved names that start out unticked: the testing ones, and any the mac marks as off
    static var untickedRecipients: Set<String> { testingRecipients.union(UserDefaults.standard.stringArray(forKey: "off") ?? []) }

    /// a saved recipient's name as the app shows it: the chat's real name where the mac gave one
    /// (wechat chats), otherwise the short name in sentence case
    var recipientLabel: String {
        ((UserDefaults.standard.dictionary(forKey: "labels") as? [String: String]) ?? [:])[self] ?? sentenceCased
    }

    /// capitalises the first letter of each sentence; the mac words its messages in lowercase
    var sentenceCased: String {
        var out = ""
        var starting = true
        for character in self {
            if starting, character.isLetter {
                out += character.uppercased()
                starting = false
            } else {
                out.append(character)
                if character == "." || character == "?" || character == "!" { starting = true }
                else if !character.isWhitespace { starting = false }
            }
        }
        return out
    }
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
    private struct PairResponse: Decodable { let device: String; let recipients: [String]; let photoOnly: [String]?; let imessage: [String]?; let kinds: [String: String]?; let labels: [String: String]?; let testing: [String]?; let off: [String]? }
    private struct RecipientsResponse: Decodable { let recipients: [String]; let photoOnly: [String]?; let imessage: [String]?; let kinds: [String: String]?; let labels: [String: String]?; let testing: [String]?; let off: [String]? }
    // images only, no text field. a photo goes either as its file or as the id the mac gave it when
    // it was staged. `framed` tells the mac the phone has drawn the frame already
    private struct SendRequest: Encodable { let to: String; let images: [OutgoingImage]; let photos: [String]; let framed: Bool }
    private struct StageRequest: Encodable { let image: OutgoingImage }
    private struct StageResponse: Decodable { let photo: String }

    /// the receiver's address. the simulator can be pointed at a test receiver with `-baseURL <url>`
    static var baseURL: URL {
        #if DEBUG && targetEnvironment(simulator)
        if let override = UserDefaults.standard.string(forKey: "baseURL"), let url = URL(string: override) { return url }
        #endif
        return Config.baseURL
    }
    private struct ErrorResponse: Decodable { let error: String }

    static func pair(code: String) async throws -> [String] {
        let key = try DeviceKey.loadOrCreate()
        let body = try JSONEncoder().encode(PairRequest(code: code, publicKey: key.publicKeyBase64, name: await UIDevice.current.name))
        let data = try await request("POST", "/pair", body: body, key: key, device: "")
        let response = try JSONDecoder().decode(PairResponse.self, from: data)
        UserDefaults.standard.set(response.photoOnly ?? [], forKey: "photoOnly")
        UserDefaults.standard.set(response.imessage ?? [], forKey: "imessage")
        UserDefaults.standard.set(response.kinds ?? [:], forKey: "kinds")
        UserDefaults.standard.set(response.labels ?? [:], forKey: "labels")
        UserDefaults.standard.set(response.testing ?? [], forKey: "testing")
        UserDefaults.standard.set(response.off ?? [], forKey: "off")
        deviceID = response.device
        return response.recipients
    }

    /// the saved names, which are also stored for the next launch along with the ones that go out over imessage
    static func recipients() async throws -> [String] {
        let data = try await signed("GET", "/recipients", body: nil)
        let response = try JSONDecoder().decode(RecipientsResponse.self, from: data)
        UserDefaults.standard.set(response.recipients, forKey: "recipients")
        UserDefaults.standard.set(response.imessage ?? [], forKey: "imessage")
        UserDefaults.standard.set(response.kinds ?? [:], forKey: "kinds")
        UserDefaults.standard.set(response.labels ?? [:], forKey: "labels")
        UserDefaults.standard.set(response.testing ?? [], forKey: "testing")
        UserDefaults.standard.set(response.off ?? [], forKey: "off")
        return response.recipients
    }

    /// uploads one framed photo ahead of time. the mac keeps it for the sends that follow and
    /// answers with its id for it
    static func stage(_ image: OutgoingImage) async throws -> String {
        let data = try await signed("POST", "/stage", body: try JSONEncoder().encode(StageRequest(image: image)))
        return try JSONDecoder().decode(StageResponse.self, from: data).photo
    }

    /// sends one framed photo to one recipient: by its id if the mac already has it, uploading it otherwise
    static func send(to: String, framed image: OutgoingImage, staged: String?) async throws {
        if let staged {
            do {
                _ = try await signed("POST", "/send", body: try JSONEncoder().encode(SendRequest(to: to, images: [], photos: [staged], framed: true)))
                return
            } catch APIError.message(let reason) where reason == "photo expired" {
                // the mac cleared it (they last an hour): fall through and upload it again
            }
        }
        _ = try await signed("POST", "/send", body: try JSONEncoder().encode(SendRequest(to: to, images: [image], photos: [], framed: true)))
    }

    private static func signed(_ method: String, _ path: String, body: Data?) async throws -> Data {
        guard let device = deviceID else { throw APIError.message("Not paired") }
        return try await request(method, path, body: body, key: try DeviceKey.loadOrCreate(), device: device)
    }

    private static func request(_ method: String, _ path: String, body: Data?, key: DeviceKey, device: String) async throws -> Data {
        let payload = body ?? Data()
        let timestamp = String(Int(Date().timeIntervalSince1970 * 1000))
        var random = [UInt8](repeating: 0, count: 18)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { throw APIError.message("Couldn't make a nonce") }
        let nonce = Data(random).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let bodyHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let canonical = ["multi-platform-broadcast-v1", method, path, timestamp, nonce, bodyHash].joined(separator: "\n")

        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.httpBody = body
        // the mac answers a send only once the app it drives has finished, and gives that up to
        // two minutes: wechat alone can take most of a minute to find a chat. waiting less than
        // that reads a slow send as an unreachable mac, and the recipients after it are never tried
        if path == "/send" { req.timeoutInterval = 150 }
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
            throw APIError.message("Can't reach the Mac. Is Tailscale on, and is the Mac awake?")
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.message("Bad response") }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 { throw APIError.message("The Mac rejected this phone. Unpair from the menu and pair again") }
            let reason = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?.error ?? "Error \(http.statusCode)"
            throw APIError.message(reason)
        }
        return data
    }
}
