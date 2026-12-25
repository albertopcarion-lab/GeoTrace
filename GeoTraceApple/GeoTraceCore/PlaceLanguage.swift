import Foundation

/// Language for city and country names.
public enum PlaceLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system, local
    case english = "en", traditionalChinese = "zh-Hant", simplifiedChinese = "zh-Hans"
    case japanese = "ja", korean = "ko", thai = "th", french = "fr", german = "de"
    case spanish = "es", italian = "it", portuguese = "pt"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "Same as iPhone"
        case .local: return "Local (日本, 台灣, France…)"
        case .english: return "English"
        case .traditionalChinese: return "繁體中文"
        case .simplifiedChinese: return "简体中文"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .thai: return "ไทย"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .italian: return "Italiano"
        case .portuguese: return "Português"
        }
    }

    /// Main written language of a country, for `local`. Nil where the phone's language is used instead.
    public static func localLanguage(countryCode: String) -> String? {
        switch countryCode.uppercased() {
        case "JP": return "ja"
        case "CN": return "zh-Hans"
        case "TW", "HK", "MO": return "zh-Hant"
        case "KR": return "ko"
        case "TH": return "th"
        case "VN": return "vi"
        case "ID": return "id"
        case "MY", "BN": return "ms"
        case "FR", "MC": return "fr"
        case "DE", "AT", "LI": return "de"
        case "IT", "SM", "VA": return "it"
        case "ES", "MX", "AR", "CL", "CO", "PE", "CU", "UY": return "es"
        case "PT", "BR": return "pt"
        case "NL": return "nl"
        case "SE": return "sv"
        case "NO": return "nb"
        case "DK": return "da"
        case "FI": return "fi"
        case "PL": return "pl"
        case "CZ": return "cs"
        case "HU": return "hu"
        case "GR", "CY": return "el"
        case "TR": return "tr"
        case "RU": return "ru"
        case "UA": return "uk"
        case "IL": return "he"
        case "EG", "AE", "SA", "QA", "MA", "JO", "OM", "KW", "BH": return "ar"
        case "GB", "US", "AU", "NZ", "IE", "CA", "SG", "PH", "ZA": return "en"
        default: return nil
        }
    }
}
