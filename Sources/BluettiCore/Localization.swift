// User-facing text from BluettiCore, translated by the app's Localizable.strings
// (Resources/Localization). Keys are the English text; tests and Linux builds,
// which have no translations, get the English back.

import Foundation

/// The translation of `key` in the app bundle, or `key` itself.
public func loc(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

/// `key` is a format string ("%lld min"): translated, then filled in with the user's locale
/// (decimal comma where it is used).
public func loc(_ key: String, _ args: CVarArg...) -> String {
    String(format: loc(key), locale: Locale.current, arguments: args)
}
