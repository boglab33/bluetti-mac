// The app's own language, chosen in settings. It is the same per-app setting
// as System Settings → General → Language & Region → Applications: the
// AppleLanguages default in the app's domain. Nil follows macOS.

import AppKit
import Foundation

enum AppLanguage {
    private static let key = "AppleLanguages"

    /// The translations in the app bundle, e.g. "en", "uk", "pt-BR".
    static var available: [String] {
        // Info.plist's CFBundleLocalizations and the .lproj folders, each language once.
        Set(Bundle.main.localizations).subtracting(["Base"]).sorted { name($0) < name($1) }
    }

    /// The chosen language as one of `available`, or nil for the macOS one.
    static var chosen: String? {
        get {
            guard let id = Bundle.main.bundleIdentifier,
                  let first = (UserDefaults.standard.persistentDomain(forName: id)?[key] as? [String])?.first
            else { return nil }
            // System Settings may write "uk-UA" where the bundle has "uk".
            let all = available
            if all.contains(first) { return first }
            let lang = Locale(identifier: first).language
            return all.first { Locale(identifier: $0).language.isEquivalent(to: lang) }
                ?? all.first { Locale(identifier: $0).language.languageCode == lang.languageCode }
        }
        set {
            if let newValue {
                UserDefaults.standard.set([newValue], forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    /// The language's own name: "Українська", "Deutsch", "日本語".
    static func name(_ code: String) -> String {
        let name = Locale(identifier: code).localizedString(forIdentifier: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Quits and opens the app again once this process has gone.
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 $1 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$0\"",
                          Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try task.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }
}
