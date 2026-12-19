import SwiftUI

extension Notification.Name {
  static let shotLanguageChanged = Notification.Name("Shot42LanguageChanged")
}

enum Language {
  static let key = "shotLanguage"
  static var english: Bool { UserDefaults.standard.string(forKey: key) == "en" }
}

func tr(_ zh: String, _ en: String) -> String {
  Language.english ? en : zh
}

struct LanguagePicker: View {
  @AppStorage(Language.key) var language = "zh-Hans"
  var body: some View {
    Picker("语言 / Language", selection: $language) {
      Text("简体中文").tag("zh-Hans")
      Text("English").tag("en")
    }
    .pickerStyle(.menu)
  }
}
