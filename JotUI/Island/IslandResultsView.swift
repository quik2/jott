import AppKit
import SwiftUI

// What a typed line found: a quiet note if there is one, the top hit shown
// already open (a setting with its control, or the row Return runs), up to
// two extras, and "Show N more".

struct IslandResultsView: View {
    @Bindable var model: IslandModel

    var body: some View {
        let r = model.results
        let groups = Set(r.items.map(\.group)).count > 1
        VStack(spacing: 0) {
            if r.pending {
                IslandPlain(text: r.gettingReady ? "Jott is getting ready\u{2026}" : "Reading\u{2026}")
                    .accessibilityLabel("Jott is reading the line")
            }
            if r.retry {
                IslandRow(model: model, key: "retry", title: Text("Jott couldn\u{2019}t read that just now"),
                          action: { model.retryRead() }) {
                    EmptyView()
                } trail: {
                    IslandHint(verb: "Try again")
                }
            }
            if let note = r.note { IslandPlain(text: note.text) }
            if let hit = r.hit {
                if groups, !opensWithHeader(hit) { IslandHeader(text: hit.group, first: r.note == nil) }
                hitView(hit)
            }
            ForEach(Array(r.inline.enumerated()), id: \.element.key) { i, item in
                let prev = i == 0 ? r.hit : r.inline[i - 1]
                if groups, prev?.group != item.group { IslandHeader(text: item.group) }
                extra(item).opacity(r.pending ? 0.45 : 1)
            }
            if !r.more.isEmpty {
                if model.moreOpen {
                    ForEach(r.more, id: \.key) { extra($0).opacity(r.pending ? 0.45 : 1) }
                        .transition(.island())
                } else {
                    IslandRow(model: model, key: "more",
                              title: Text("Show \(r.more.count) more \(Image(systemName: "chevron.down"))").foregroundStyle(IslandPalette.fg2),
                              compact: true, action: { model.openMore() }) {
                        EmptyView()
                    } trail: { EmptyView() }
                    .transition(.opacity.animation(IslandMotion.leave))
                }
            }
        }
    }

    // MARK: The hit, open

    /// A setting with a control shows its own name over it.
    private func opensWithHeader(_ hit: IslandItem) -> Bool {
        if case .setting(let s) = hit { return !s.isToggle && s != .about }
        return false
    }

    @ViewBuilder private func hitView(_ hit: IslandItem) -> some View {
        switch hit {
        case .setting(.about):
            IslandAboutLine(model: model)
        case .setting(let s) where s.isToggle:
            toggleRow(s)
        case .setting(let s):
            IslandHeader(text: title(s), first: model.results.note == nil)
            settingControl(s, top: true)
        default:
            itemRow(hit)
        }
    }

    @ViewBuilder private func settingControl(_ s: IslandSetting, top: Bool) -> some View {
        switch s {
        case .writing(let k): IslandStyleRows(model: model, kind: k, sentence: sentence(k), top: top)
        case .microphone: IslandMicList(model: model, top: top)
        case .polish: IslandPolishControl(model: model)
        case .shortcut: IslandShortcutLines(model: model)
        case .keepHistory: IslandKeepControl(model: model)
        case .words: IslandWordsList(model: model)
        case .voiceMacros: IslandMacrosList(model: model)
        case .handsFree:
            IslandKeyLine(title: "Turn hands-free on and off", caption: "Or add Space while holding fn", model: model, role: .handsFree)
        case .pasteLast: IslandKeyLine(title: "Paste your last dictation again", model: model, role: .pasteLast)
        case .about: IslandAboutLine(model: model)
        default: EmptyView()
        }
    }

    /// The app in front writes the Here sentence; kinds write their own.
    private func sentence(_ k: AppKind) -> String { k == model.appKind ? IslandSample.here : IslandSample.sentence(for: k) }

    private func title(_ s: IslandSetting) -> String {
        if case .writing(let k) = s, k == model.appKind, let name = model.pasteTarget?.appName,
           IslandSearch.fold(model.query).contains(IslandSearch.fold(name)) {
            return "Writing in \(name)"
        }
        return s.title
    }

    // MARK: Rows

    @ViewBuilder private func extra(_ item: IslandItem) -> some View {
        switch item {
        case .setting(.about): IslandAboutLine(model: model)
        case .setting(let s) where s.isToggle: toggleRow(s)
        case .setting(let s):
            let open = model.isExpanded(item.key)
            IslandRow(model: model, key: item.key, title: Text.marked(title(s), query: model.query), hideHighlight: open,
                      action: { model.toggleExpanded(item.key, depth: 0) }) {
                lead(s)
            } trail: {
                Text(model.value(s)).font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
            }
            IslandExpansion(open: open) { settingControl(s, top: false) }
        default:
            itemRow(item)
        }
    }

    @ViewBuilder private func lead(_ s: IslandSetting) -> some View {
        if case .writing(let k) = s, k == model.appKind, let id = model.pasteTarget?.bundleID {
            IslandAppIcon(bundleID: id)
        } else {
            IslandGlyph(symbol: Self.symbol(s))
        }
    }

    static func symbol(_ s: IslandSetting) -> String {
        switch s {
        case .shortcut: return "keyboard"
        case .sounds: return "speaker.wave.2"
        case .openAtLogin: return "power"
        case .microphone: return "mic"
        case .polish: return "sparkles"
        case .words: return "book.closed"
        case .keepHistory: return "clock"
        case .screenContext: return "eye"
        case .writing: return "pencil"
        case .pressEnter: return "return"
        case .voiceMacros: return "text.bubble"
        case .handsFree: return "hand.raised"
        case .pasteLast: return "doc.on.clipboard"
        case .about: return "info.circle"
        }
    }

    private func toggleRow(_ s: IslandSetting) -> some View {
        IslandRow(model: model, key: IslandItem.setting(s).key, title: Text.marked(s.title, query: model.query),
                  subtitle: Text(Self.caption(s)), action: { model.toggle(s) }) {
            EmptyView()
        } trail: {
            IslandToggle(on: model.isOn(s))
        }
    }

    static func caption(_ s: IslandSetting) -> String {
        switch s {
        case .sounds: return "Plays when Jott starts and stops listening"
        case .openAtLogin: return "Starts Jott when you log in"
        case .screenContext: return "Reads names on screen to spell them right"
        case .pressEnter: return "Ends a dictation with Return when you say it last"
        default: return ""
        }
    }

    @ViewBuilder private func itemRow(_ item: IslandItem) -> some View {
        let done = model.done == item.key
        switch item {
        case .said(let e):
            IslandRow(model: model, key: item.key, title: Text.marked(e.text, query: model.query),
                      subtitle: Text("\(e.appName ?? "Jott") \u{00B7} \(IslandTime.label(e.date, now: model.services.now()))"),
                      action: { model.paste(e) }) {
                IslandAppIcon(bundleID: e.appBundleID)
            } trail: {
                IslandHint(verb: (model.pasteTarget?.canPaste ?? false) ? "Paste" : "Copy")
            }
        case .addWord(let w):
            IslandRow(model: model, key: item.key, title: Text.bolding("Add \u{201C}\(w)\u{201D} to your words", w),
                      action: { model.run(item) }) {
                EmptyView()
            } trail: {
                ZStack(alignment: .trailing) {
                    IslandHint(verb: "Add").opacity(done ? 0 : 1)
                    IslandCheck(on: done)
                }
            }
        case .change(let c):
            let row = model.changeRow(c)
            IslandRow(model: model, key: item.key, title: Text.bolding(row.text, row.bold), action: { model.run(item) }) {
                EmptyView()
            } trail: {
                ZStack(alignment: .trailing) {
                    IslandHint(verb: row.verb).opacity(done ? 0 : 1)
                    IslandCheck(on: done)
                }
            }
        case .setting:
            EmptyView()
        }
    }
}
