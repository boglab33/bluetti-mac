// Finds the EcoFlow user ID by signing in once. EcoFlow stations ask for a
// hash of the account's user ID on every Bluetooth connection; after this one
// request everything is local. The password is sent only here and not kept.
//
// Same request as ha-ef-ble's eflib/login.py (github.com/rabits/ha-ef-ble,
// Apache-2.0, Copyright the ha-ef-ble contributors), rewritten in Swift.

import Foundation

enum EcoFlowAccount {
    enum Region: String, CaseIterable, Identifiable {
        case global = "api", europe = "api-e", americas = "api-a", china = "api-cn"
        var id: String { rawValue }
        var name: String {
            switch self {
            case .global: String(localized: "Global")
            case .europe: String(localized: "Europe")
            case .americas: String(localized: "Americas")
            case .china: String(localized: "China (phone number)")
            }
        }
    }

    static func userID(login: String, password: String, region: Region) async throws -> String {
        let login = login.trimmingCharacters(in: .whitespaces)
        var body: [String: Any] = [
            "scene": "IOT_APP",
            "appVersion": "1.0.0",
            "password": Data(password.utf8).base64EncodedString(),
            "oauth": ["bundleId": "com.ef.EcoFlow"],
            "userType": "ECOFLOW",
        ]
        if region == .china {
            body["phone"] = login.hasPrefix("+86") ? String(login.dropFirst(3)) : login
        } else {
            body["email"] = login
        }
        var request = URLRequest(url: URL(string: "https://\(region.rawValue).ecoflow.com/auth/login")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BLEError("EcoFlow sign-in failed (server error)")
        }
        let code = json["code"] as? String ?? (json["code"] as? Int).map(String.init) ?? ""
        guard code == "0" else {
            throw BLEError("EcoFlow sign-in failed: \(json["message"] as? String ?? "code \(code)")")
        }
        let user = (json["data"] as? [String: Any])?["user"] as? [String: Any]
        if let id = user?["userId"] as? String { return id }
        if let id = user?["userId"] as? Int { return String(id) }
        throw BLEError("EcoFlow sign-in worked but sent no user ID")
    }
}
