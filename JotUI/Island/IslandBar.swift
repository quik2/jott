import AppKit
import SwiftUI

// The open island's content, laid out from its bottom edge up: the bar
// (search glyph, the field, ⋯ or the toast), the chips' room, and the panel
// or results above. It lives in the card layer, under the glass's mask.

struct IslandOpenContent: View {
    @Bindable var model: IslandModel
    @Namespace private var list
    @FocusState private var focused: Bool

    var body: some View {
        let chipRoom = (model.view?.isChip ?? false) && !model.showsResults
        let down = model.growsDown
        VStack(spacing: 0) {
            if down { barAndLine(down) } else { Spacer(minLength: 0) }
            if model.hasPanel && !down { panelArea }
            if chipRoom { Color.clear.frame(height: IslandMetric.chipRoom) }
            if model.hasPanel && down { panelArea }
            if down { Spacer(minLength: 0) } else { barAndLine(down) }
        }
        .padding(1)
        .frame(width: IslandMetric.width)
        // No animation here: the content takes its new height at once and
        // the glass's mask (Core Animation, the same spring) reveals it, so
        // the content is not re-laid out on every frame of the spring.
    }

    @ViewBuilder private func barAndLine(_ down: Bool) -> some View {
        let line = Rectangle().fill(IslandPalette.hair).frame(height: 1)
            .opacity(model.hasPanel ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: model.hasPanel)
        if down { bar.frame(height: IslandMetric.barHeight - 3); line } else { line; bar.frame(height: IslandMetric.barHeight - 3) }
    }

    private var panelArea: some View {
        panel
            .frame(height: model.panelHeight)
            .transition(.opacity.animation(IslandMotion.leave))
    }

    // MARK: Panel

    private var panelKey: String {
        if model.showsResults { return "results" }
        return model.view.map { "\($0)" } ?? "none"
    }

    private var panel: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                Group {
                    if model.showsResults {
                        IslandResultsView(model: model)
                    } else {
                        switch model.view {
                        case .mic?: IslandMicList(model: model)
                        case .polish?: IslandPolishControl(model: model)
                        case .here?: IslandHerePanel(model: model)
                        case .all?: IslandAllSettings(model: model)
                        case nil: EmptyView()
                        }
                    }
                }
                .id(panelKey)
                .transition(.island(delay: 0.08 + IslandMotion.at55, reduce: model.reduceMotion))
            }
            .padding(8)
            .environment(\.islandList, list)
            .animation(IslandMotion.highlight, value: model.highlight)
            .animation(IslandMotion.h.animation, value: model.expanded)
            .animation(IslandMotion.h.animation, value: model.moreOpen)
            .onGeometryChange(for: CGFloat.self) { $0.size.height - 16 } action: { h in
                if abs(model.contentHeight - h) > 0.5 { model.contentHeight = h }
            }
            .onHover { inside in if !inside { model.highlight = model.homeRow } }
        }
        .scrollIndicators(.hidden)
        .mask(IslandScrollFade(active: model.contentHeight + 16 > model.panelHeight + 1))
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(IslandPalette.fg2)
                .frame(width: 16)
            TextField("", text: $model.query, prompt: Text(model.toast == nil ? "Search or tell Jott\u{2026}" : "")
                .foregroundStyle(IslandPalette.fg2))
                .textFieldStyle(.plain)
                .font(IslandFont.input)
                .foregroundStyle(IslandPalette.fg)
                .tint(IslandPalette.teal)
                .focused($focused)
                .onSubmit { _ = model.runHighlighted() }
            trailing
        }
        .padding(.leading, 18)
        .padding(.trailing, 9)
        .onAppear { focused = model.fieldFocused }
        .onChange(of: model.fieldFocused) { _, f in focused = f }
        .onChange(of: focused) { _, f in if model.fieldFocused != f { model.fieldFocused = f } }
    }

    @ViewBuilder private var trailing: some View {
        ZStack(alignment: .trailing) {
            if let toast = model.toast {
                IslandToastView(toast: toast) { model.undoToast() }
                    .transition(.island(delay: 0.04))
                    .id(toast.id)
            } else {
                IslandMoreButton(on: model.view == .all) { model.show(.all) }
                    .transition(.island(delay: 0.1))
            }
        }
        .frame(height: 32)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// ⋯ in a 32 pt circle.
struct IslandMoreButton: View {
    var on: Bool
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(on || hover ? IslandPalette.fg : IslandPalette.fg2)
            .frame(width: 32, height: 32)
            .background(Circle().fill(on || hover ? IslandPalette.sel : .clear))
            .contentShape(Circle())
            .onHover { hover = $0 }
            .islandButton("All settings", action: action)
    }
}

/// "Email set to Formal · Undo".
struct IslandToastView: View {
    var toast: IslandToast
    var undo: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 0) {
            if toast.undo != nil {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IslandPalette.fg).padding(.trailing, 6)
            }
            Text(toast.text).foregroundStyle(IslandPalette.fg)
            if toast.undo != nil {
                Text(" \u{00B7} ").foregroundStyle(IslandPalette.fg2)
                Text("Undo")
                    .foregroundStyle(hover ? IslandPalette.fg : IslandPalette.fg2)
                    .padding(.horizontal, 4)
                    .background(Capsule().fill(hover ? IslandPalette.sel : .clear))
                    .onHover { hover = $0 }
                    .islandButton("Undo", action: undo)
            }
        }
        .font(IslandFont.body)
        .lineLimit(1)
        .fixedSize()
        .frame(height: 20)
        .padding(.trailing, 4)
    }
}

/// The scroller's edges fade only where there is more to see.
struct IslandScrollFade: View {
    var active: Bool
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: active ? 16 : 0)
            Color.black
        }
    }
}

// MARK: Chips

/// Microphone, Polish and the app in front. Above the bar they are glass of
/// their own; with a panel open they are its tabs, inside the glass.
struct IslandChips: View {
    @Bindable var model: IslandModel
    var delay: Double

    var body: some View {
        HStack(spacing: 8) {
            if model.showsChips {
                ForEach(Array(IslandView.chips.enumerated()), id: \.offset) { i, v in
                    IslandChip(model: model, view: v, focused: model.chipFocus == i)
                        .transition(.island(delay: delay + Double(i) * IslandMotion.chipStagger, dy: 4, reduce: model.reduceMotion))
                }
            }
        }
        .frame(height: IslandMetric.chipHeight)
    }
}

struct IslandChip: View {
    @Bindable var model: IslandModel
    var view: IslandView
    var focused: Bool
    @State private var hover = false

    var body: some View {
        let inPanel = model.view?.isChip == true
        let selected = model.view == view
        HStack(spacing: 6) {
            icon.opacity(inPanel && !selected ? 0.7 : 1)
            label
        }
        .font(IslandFont.body)
        .foregroundStyle(inPanel ? (selected ? Color.white : (hover ? IslandPalette.fg : IslandPalette.fg2)) : IslandPalette.fg)
        .padding(.leading, 9)
        .padding(.trailing, 12)
        .frame(height: IslandMetric.chipHeight)
        .background { if !inPanel { glass } }
        .contentShape(Capsule())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.2), value: inPanel)
        .islandButton(accessibilityName) { model.show(view) }
        .accessibilityAddTraits(model.view == view ? .isSelected : [])
    }

    private var glass: some View {
        let shape = Capsule(style: .continuous)
        let fill: Color = focused ? Color(.sRGB, red: 54 / 255, green: 54 / 255, blue: 60 / 255, opacity: 0.62)
            : hover ? Color(.sRGB, red: 40 / 255, green: 40 / 255, blue: 46 / 255, opacity: 0.56)
            : Color(.sRGB, red: 24 / 255, green: 24 / 255, blue: 28 / 255, opacity: 0.6)
        return shape.fill(fill)
            .glassEffect(.regular, in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(focused ? 0.30 : 0.10), lineWidth: 1))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center),
                                        lineWidth: 1).padding(0.5))
            .shadow(color: .black.opacity(0.38), radius: 14, y: 10)
            .transition(.opacity.animation(.easeOut(duration: 0.15)))
    }

    @ViewBuilder private var icon: some View {
        switch view {
        case .mic:
            Image(systemName: "mic").font(.system(size: 13))
        case .polish:
            Image(systemName: "sparkles").font(.system(size: 13))
        case .here:
            IslandAppIcon(bundleID: model.pasteTarget?.bundleID, size: 16)
        case .all:
            EmptyView()
        }
    }

    private var accessibilityName: String {
        switch view {
        case .mic: return "Microphone, \(model.micShortName)"
        case .polish: return "Polish, \(model.polishValue)"
        case .here: return "\(model.appName), \(model.services.settings.style(for: model.appKind).islandTitle)"
        case .all: return "All settings"
        }
    }

    /// The value after "·": quiet on glass, the tab's own ink in a panel.
    private var inPanelValue: Color {
        guard model.view?.isChip == true else { return IslandPalette.fg2 }
        return model.view == view ? .white : (hover ? IslandPalette.fg : IslandPalette.fg2)
    }

    @ViewBuilder private var label: some View {
        switch view {
        case .mic:
            HStack(spacing: 6) {
                Text(model.micShortName)
                if case .listening = model.pill, model.voiceLevel > 0.3 {
                    Circle().fill(IslandPalette.teal).frame(width: 6, height: 6).transition(.opacity)
                }
            }
        case .polish:
            Text.two("Polish", " \u{00B7} \(model.polishValue)", second: inPanelValue)
        case .here:
            Text.two(model.appName, " \u{00B7} \(model.services.settings.style(for: model.appKind).islandTitle)", second: inPanelValue)
        case .all:
            EmptyView()
        }
    }
}
