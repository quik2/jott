import Foundation

/// Which kind of app a dictation goes into, from its bundle identifier only.
/// Matching is exact and case-insensitive. Everything not listed (every
/// browser, and a missing identifier) is `.other`: Gmail or WhatsApp in a
/// browser look like the browser, because Jott never reads addresses.
enum AppKindTable {
    /// To add an app, add its identifier (from
    /// `mdls -name kMDItemCFBundleIdentifier /Applications/Name.app`).
    static let entries: [AppKind: [String]] = [
        .personal: [
            "com.apple.MobileSMS",                 // Messages
            "net.whatsapp.WhatsApp",               // WhatsApp
            "desktop.WhatsApp",                    // WhatsApp (older desktop app)
            "ru.keepcoder.Telegram",               // Telegram (App Store)
            "com.tdesktop.Telegram",               // Telegram Desktop
            "org.whispersystems.signal-desktop",   // Signal
            "com.hnc.Discord",                     // Discord
            "com.hnc.DiscordPTB",
            "com.hnc.DiscordCanary",
            "com.facebook.archon",                 // Messenger (App Store)
            "com.facebook.archon.developerID",     // Messenger (direct download)
            "com.viber.osx",                       // Viber
            "jp.naver.line.mac",                   // LINE
            "com.tencent.xinWeChat",               // WeChat
        ],
        .work: [
            "com.tinyspeck.slackmacgap",           // Slack
            "com.microsoft.teams",                 // Microsoft Teams classic
            "com.microsoft.teams2",                // Microsoft Teams
        ],
        .email: [
            "com.apple.mail",                      // Mail
            "com.microsoft.Outlook",               // Outlook
            "com.readdle.smartemail-Mac",          // Spark Classic
            "com.readdle.SparkDesktop",            // Spark
            "com.readdle.SparkDesktop.appstore",
            "com.superhuman.electron",             // Superhuman
            "com.mimestream.Mimestream",           // Mimestream
            "it.bloop.airmail2",                   // Airmail
            "org.mozilla.thunderbird",             // Thunderbird
            "com.freron.MailMate",                 // MailMate
        ],
        .aiAndCode: [
            "com.anthropic.claudefordesktop",      // Claude
            "com.openai.chat",                     // ChatGPT
            "com.openai.codex",                    // Codex (and ChatGPT's newer app)
            "com.todesktop.230313mzl4w4u92",       // Cursor
            "com.exafunction.windsurf",            // Windsurf
            "com.microsoft.VSCode",                // Visual Studio Code
            "com.microsoft.VSCodeInsiders",
            "dev.zed.Zed",                         // Zed
            "com.apple.dt.Xcode",                  // Xcode
        ] + terminals,
    ]

    /// Terminals, a part of `.aiAndCode`: Polish types no final full stop in them.
    static let terminals: [String] = [
        "com.apple.Terminal",                      // Terminal
        "com.mitchellh.ghostty",                   // Ghostty
        "com.googlecode.iterm2",                   // iTerm2
        "dev.warp.Warp-Stable",                    // Warp
        "org.alacritty",                           // Alacritty
        "net.kovidgoyal.kitty",                    // kitty
        "com.github.wez.wezterm",                  // WezTerm
    ]

    static func isTerminal(_ identifier: String?) -> Bool {
        guard let identifier = identifier?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return terminals.contains { $0.lowercased() == identifier }
    }

    /// Apps whose fields render a rich paste: a dictation with lists or
    /// paragraphs also goes on the pasteboard as HTML (`RichPaste`), so "- "
    /// lines become a real list. A browser's plain text box still takes the
    /// plain text; its rich editors (Gmail's compose, say) take the HTML.
    static let richPaste: [String] = [
        "com.tinyspeck.slackmacgap",               // Slack
        "notion.id",                               // Notion
        "com.linear",                              // Linear
        "com.apple.mail",                          // Mail
        "com.google.Chrome",                       // Chrome
        "com.google.Chrome.canary",
        "com.apple.Safari",                        // Safari
        "company.thebrowser.Browser",              // Arc
        "com.brave.Browser",                       // Brave
        "com.microsoft.edgemac",                   // Edge
        "org.mozilla.firefox",                     // Firefox
    ]

    static func rendersRichPaste(_ identifier: String?) -> Bool {
        guard let identifier = identifier?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return richPaste.contains { $0.lowercased() == identifier }
    }

    private static let lookup: [String: AppKind] = {
        var map: [String: AppKind] = [:]
        for (kind, identifiers) in entries {
            for identifier in identifiers { map[identifier.lowercased()] = kind }
        }
        return map
    }()

    static func kind(forBundleIdentifier identifier: String?) -> AppKind {
        guard let identifier = identifier?.trimmingCharacters(in: .whitespaces), !identifier.isEmpty else {
            return .other
        }
        return lookup[identifier.lowercased()] ?? .other
    }
}

/// One style per kind of app in UserDefaults ("dictation_style_personal"
/// and so on). Missing or unknown values read as `.formal`, so nothing
/// changes until the user chooses. "AI and code" was split out of
/// "Everything else": until it has a value of its own it takes that one, so
/// a terminal keeps the style it had before the split.
enum DictationStyleStore {
    static func key(for kind: AppKind) -> String { "dictation_style_\(kind.rawValue)" }

    static func load(from defaults: UserDefaults) -> [AppKind: DictationStyle] {
        var styles: [AppKind: DictationStyle] = [:]
        let stored = { (kind: AppKind) in defaults.string(forKey: key(for: kind)).flatMap(DictationStyle.init(rawValue:)) }
        for kind in AppKind.allCases {
            styles[kind] = stored(kind) ?? (kind == .aiAndCode ? stored(.other) : nil) ?? .formal
        }
        return styles
    }

    static func save(_ styles: [AppKind: DictationStyle], to defaults: UserDefaults) {
        for kind in AppKind.allCases {
            defaults.set((styles[kind] ?? .formal).rawValue, forKey: key(for: kind))
        }
    }
}
