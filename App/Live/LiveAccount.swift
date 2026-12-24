// Modified by the NanoDive project (2026) from Skydive for iOS (JuanQuenga/skydive-ios, Apache-2.0),
// Examples/CellUseDemo/GlideAccount.swift: other names, own instructions and messages, no usage display.
import Foundation
import Observation
import Security

struct LiveAccountError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct LiveSignIn: Codable {
    let access: String
    let refresh: String?
    let accountID: String?
    let expires: Date?
}

struct LiveVault {
    private var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "omnidive") + ".chatgpt",
         kSecAttrAccount as String:"session"]
    }
    func read() -> LiveSignIn? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(LiveSignIn.self,from:data)
    }
    func write(_ session:LiveSignIn) throws {
        let attributes:[String:Any] = [kSecValueData as String:try JSONEncoder().encode(session),
            kSecAttrAccessible as String:kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes){ _,v in v } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw LiveAccountError("Unlock your phone to save your sign-in.") }
    }
    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw LiveAccountError("Couldn’t remove the saved sign-in. Unlock your iPhone and try again.")
        }
    }
}

@MainActor @Observable final class LiveAccount {
    private let issuer = "https://auth.openai.com"
    private let client = "app_EMoamEEZ73f0CkXaXp7hrann"
    private let http = URLSession(configuration: .ephemeral)
    private let vault = LiveVault()
    private var session = LiveVault().read()
    func restoreIfNeeded() {
        if session == nil && !busy { session = vault.read() }
    }
    private(set) var code = ""
    private(set) var busy = false
    var signedIn: Bool { session != nil }

    private func post(_ path: String, _ values: [String:String], form: Bool = false) async throws -> [String:Any]? {
        var request = URLRequest(url: URL(string: issuer + path)!, timeoutInterval: 18)
        request.httpMethod = "POST"
        if form {
            var parts = URLComponents()
            parts.queryItems = values.map { URLQueryItem(name:$0.key,value:$0.value) }
            request.httpBody = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B").data(using:.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField:"Content-Type")
        } else {
            request.httpBody = try JSONEncoder().encode(values)
            request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        }
        let (data,response) = try await http.data(for:request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if path.hasSuffix("deviceauth/token"), [403,404].contains(status) { return nil }
        if values["grant_type"] == "refresh_token", [400,401].contains(status) {
            try logout()
            throw LiveAccountError("Your sign-in expired. Connect ChatGPT again.")
        }
        guard status == 200, let json = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw LiveAccountError("Sign-in failed (HTTP \(status)). Check device code access in ChatGPT settings.")
        }
        return json
    }

    private(set) var browserURL: URL?
    func browserLogin() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false; browserURL = nil }
        let session = try BrowserLogin()
        let grant = try await session.wait { [weak self] in
            guard let self else { return }
            self.browserURL = session.authorizeURL(client:self.client)
        }
        browserURL = nil
        try await exchange(grant,verifier:session.verifier,redirect:BrowserLogin.redirect)
    }

    func login() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false; code = "" }
        guard let start = try await post("/api/accounts/deviceauth/usercode", ["client_id":client]),
              let id = start["device_auth_id"] as? String, let userCode = start["user_code"] as? String else {
            throw LiveAccountError("OpenAI did not return a device code.")
        }
        code = userCode
        let interval = max(2, min(60, Int(String(describing:start["interval"] ?? 5)) ?? 5))
        let end = Date().addingTimeInterval(600)
        while Date() < end {
            try await Task.sleep(for:.seconds(interval))
            guard let grant = try await post("/api/accounts/deviceauth/token", ["device_auth_id":id,"user_code":userCode]) else { continue }
            guard let auth = grant["authorization_code"] as? String, let verifier = grant["code_verifier"] as? String else {
                throw LiveAccountError("OpenAI did not complete sign-in.")
            }
            try await exchange(auth,verifier:verifier,redirect:issuer+"/deviceauth/callback")
            return
        }
        throw LiveAccountError("Sign-in expired. Request a new code.")
    }

    private func exchange(_ auth:String, verifier:String, redirect:String) async throws {
        guard let result = try await post("/oauth/token", ["grant_type":"authorization_code","code":auth,
                    "redirect_uri":redirect,"client_id":client,"code_verifier":verifier],form:true),
                  let access = result["access_token"] as? String, !access.isEmpty else {
                throw LiveAccountError("OpenAI did not complete sign-in.")
            }
            var accountID: String?
            if let token = result["id_token"] as? String {
                let parts = token.split(separator:".")
                if parts.count == 3 {
                    var payload = parts[1].replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
                    while payload.count % 4 != 0 { payload += "=" }
                    if let bytes = Data(base64Encoded:payload),
                       let fields = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any] {
                        accountID = (fields["https://api.openai.com/auth"] as? [String:Any])?["chatgpt_account_id"] as? String
                    }
                }
            }
            try save(result,access:access,accountID:accountID,previous:nil)
    }
    private func save(_ result:[String:Any],access:String,accountID:String?,previous:LiveSignIn?) throws {
        let saved = LiveSignIn(access:access,refresh:result["refresh_token"] as? String ?? previous?.refresh,
            accountID:accountID,expires:(result["expires_in"] as? Double).map { Date().addingTimeInterval($0) })
        try vault.write(saved)
        session = saved
    }
    func logout() throws {
        try vault.clear()
        session = nil
    }
    private func renew(_ old: LiveSignIn) async throws {
        guard let refresh = old.refresh, !refresh.isEmpty else {
            try logout()
            throw LiveAccountError("Your sign-in expired. Connect ChatGPT again.")
        }
        guard let result = try await post("/oauth/token",["grant_type":"refresh_token","client_id":client,"refresh_token":refresh]),
              let access = result["access_token"] as? String, !access.isEmpty,
              self.session?.access == old.access else { throw LiveAccountError("Couldn’t renew your sign-in. Try again.") }
        try save(result,access:access,accountID:old.accountID,previous:old)
    }
    /// Hands this phone's description of the call to ChatGPT and returns ChatGPT's.
    /// The address is not a public one: OpenAI can change or close it at any time.
    func answer(_ sdp: String, width: Int, height: Int, instructions: String) async throws -> String {
        if let current = session, let expiry = current.expires, expiry.timeIntervalSinceNow < 90 { try await renew(current) }
        guard let current = session else { throw LiveAccountError("Sign in to ChatGPT in Settings first.") }
        var request = URLRequest(url: URL(string: "https://chatgpt.com/realtime/sd")!, timeoutInterval: 24)
        request.httpMethod = "POST"
        request.setValue("Bearer " + current.access, forHTTPHeaderField: "Authorization")
        request.setValue(current.accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("OmniDive (iOS) SkydiveEvents/1", forHTTPHeaderField: "User-Agent")
        request.setValue("omnidive", forHTTPHeaderField: "originator")
        // "macos" names the set of mouse commands that LiveCursor turns into touches.
        let computer: [String: Any] = ["platform": "macos", "reasoning_effort": "low", "command_extensions": ["hangup"],
                                       "drawing": ["supported": ["ink", "annotations.clear"]], "previews": ["label_text"],
                                       "timing": ["sleep_mode": "relative", "client_monotonic": true, "client_action_freshness": true]]
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "session": ["type": "skydive", "computer": computer, "context": instructions],
            "transport": ["type": "webrtc", "dcid": 0, "sdp": sdp],
        ])
        var (data, response) = try await http.data(for: request)
        try Task.checkCancellation()
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            try await renew(current)
            guard let renewed = session else { throw LiveAccountError("Sign in to ChatGPT again.") }
            request.setValue("Bearer " + renewed.access, forHTTPHeaderField: "Authorization")
            (data, response) = try await http.data(for: request)
            try Task.checkCancellation()
        }
        return try Self.answer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
    }

    nonisolated static func answer(status: Int, data: Data) throws -> String {
        switch status {
        case 200, 201: break
        case 401: throw LiveAccountError("ChatGPT didn’t accept the sign-in. Sign in again.")
        case 402, 403, 404: throw LiveAccountError("This ChatGPT account has no Skydive access, or OpenAI closed this way in (\(status)).")
        case 429: throw LiveAccountError("ChatGPT’s limit is used up for now.")
        default: throw LiveAccountError("ChatGPT declined the live session (\(status)).")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let transport = json["transport"] as? [String: Any], let answer = transport["sdp"] as? String else {
            throw LiveAccountError("ChatGPT’s answer has changed. OmniDive needs an update for Live.")
        }
        return answer
    }
}
