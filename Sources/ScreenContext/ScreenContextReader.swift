import AppKit
import ApplicationServices
import os

private let screenContextLog = OSLog(subsystem: AppName.bundleIdentifier, category: "screen-context")

/// Reads "what's on screen" in the app the user dictates into, through the
/// Accessibility permission Jott already has for pasting (never Screen
/// Recording). App only; the rules it follows are in `ScreenContext.swift`.
///
/// One capture per dictation, started when recording starts, on its own
/// queue, with a hard time budget: it stops reading at `budget` and keeps
/// what it has. Nothing is written to disk or logged but sizes and times.
final class ScreenContextReader: @unchecked Sendable {
    static let shared = ScreenContextReader()

    /// How long one capture may read. Each Accessibility call is also given
    /// at most `messagingTimeout`, so a busy app cannot hold it longer.
    static let budget: TimeInterval = 0.08
    static let messagingTimeout: Float = 0.04

    private let queue = DispatchQueue(label: "\(AppName.bundleIdentifier).screen-context", qos: .userInitiated)
    // Only touched on `queue`: apps already asked to expose their web content.
    private var enabledProcesses: Set<pid_t> = []

    /// One dictation's capture. `context()` returns the result once it is
    /// ready, waiting at most until the capture's own deadline.
    final class Capture: @unchecked Sendable {
        let processIdentifier: pid_t
        fileprivate let done = DispatchGroup()
        private let lock = NSLock()
        private var result: ScreenContext?
        private let deadline: DispatchTime

        fileprivate init(processIdentifier: pid_t, deadline: DispatchTime) {
            self.processIdentifier = processIdentifier
            self.deadline = deadline
            done.enter()
        }

        fileprivate func finish(_ context: ScreenContext?) {
            lock.lock()
            result = context
            lock.unlock()
            done.leave()
        }

        /// The context, or nil when nothing was read or the capture is late.
        /// Never waits past the capture's deadline (plus one messaging timeout).
        func context() async -> ScreenContext? {
            let limit = deadline + .milliseconds(Int(ScreenContextReader.messagingTimeout * 1000))
            return await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard self.done.wait(timeout: limit) == .success else {
                        continuation.resume(returning: nil)
                        return
                    }
                    self.lock.lock()
                    let value = self.result
                    self.lock.unlock()
                    continuation.resume(returning: value)
                }
            }
        }
    }

    /// Starts reading the frontmost app, or returns nil when it must not be
    /// read: the setting is off, Accessibility is not granted, the app is
    /// Jott or a password manager. Main thread.
    func start(for app: NSRunningApplication) -> Capture? {
        guard ScreenContextPolicy.isEnabled(),
              ScreenContextPolicy.allows(bundleIdentifier: app.bundleIdentifier,
                                         ownBundleIdentifier: Bundle.main.bundleIdentifier),
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              AXIsProcessTrusted()
        else { return nil }
        let pid = app.processIdentifier
        let name = app.localizedName
        let bundleIdentifier = app.bundleIdentifier
        let started = DispatchTime.now()
        let deadline = started + .milliseconds(Int(Self.budget * 1000))
        let capture = Capture(processIdentifier: pid, deadline: deadline)
        queue.async { [self] in
            let context = read(pid: pid, appName: name, bundleIdentifier: bundleIdentifier, deadline: deadline)
            os_log(.info, log: screenContextLog, "read %d characters in %.0f ms",
                   context?.characterCount ?? 0, DictationTimings.milliseconds(since: started))
            #if JOT_ACCEPTANCE
            JotAcceptance.log("screen_context", ["chars": context?.characterCount ?? 0,
                                                  "ms": DictationTimings.milliseconds(since: started)])
            #endif
            capture.finish(context)
        }
        return capture
    }

    /// How long the read before a paste may hold the paste up.
    static let edgesBudget: TimeInterval = 0.08

    /// Right before a paste: the few characters on each side of the cursor
    /// in the focused field of `pid` (`CursorEdges`), so the text can be
    /// joined to what is there (`PasteJoin`). Nothing else is read, and
    /// nothing is kept once the paste is shaped. The same rules as the
    /// capture: nothing when the setting is off, Accessibility is not
    /// granted, the app is Jott or a password manager, or a secure field has
    /// focus. `completion` runs on the main thread within `edgesBudget`;
    /// nil there means "could not be told", and the text is typed as before.
    func readCursorEdges(pid: pid_t, bundleIdentifier: String?, completion: @escaping (CursorEdges?) -> Void) {
        guard ScreenContextPolicy.isEnabled(),
              ScreenContextPolicy.allows(bundleIdentifier: bundleIdentifier,
                                         ownBundleIdentifier: Bundle.main.bundleIdentifier),
              pid != ProcessInfo.processInfo.processIdentifier,
              AXIsProcessTrusted()
        else { return completion(nil) }
        final class Once { var done = false }
        let once = Once()
        let deliver = { (edges: CursorEdges?) in
            DispatchQueue.main.async {
                guard !once.done else { return }
                once.done = true
                completion(edges)
            }
        }
        let started = DispatchTime.now()
        queue.async { [self] in
            let edges = cursorEdges(pid: pid)
            os_log(.info, log: screenContextLog, "cursor edges %{public}@ in %.0f ms",
                   edges == nil ? "unread" : "read", DictationTimings.milliseconds(since: started))
            deliver(edges)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.edgesBudget) { deliver(nil) }
    }

    /// What has the cursor in `pid` (role, subrole and settable value only;
    /// never the text). Within ~100 ms, else `.unknown`; main thread result.
    func focusedFieldKind(pid: pid_t, bundleIdentifier: String?,
                          completion: @escaping (ScreenContextPolicy.FieldKind) -> Void) {
        guard ScreenContextPolicy.allows(bundleIdentifier: bundleIdentifier,
                                         ownBundleIdentifier: Bundle.main.bundleIdentifier),
              pid != ProcessInfo.processInfo.processIdentifier,
              AXIsProcessTrusted()
        else { return completion(.unknown) }
        final class Once { var done = false }
        let once = Once()
        let deliver = { (kind: ScreenContextPolicy.FieldKind) in
            DispatchQueue.main.async {
                guard !once.done else { return }
                once.done = true
                completion(kind)
            }
        }
        queue.async { [self] in
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value)
            if error == .noValue { return deliver(.none) }
            guard error == .success, let field = element(application, kAXFocusedUIElementAttribute) else {
                return deliver(.unknown)
            }
            let node = AXNode(field)
            deliver(ScreenContextPolicy.fieldKind(role: node.role, subrole: node.subrole,
                                                  valueSettable: settable(field, kAXValueAttribute)))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { deliver(.unknown) }
    }

    // MARK: - On the queue

    private func cursorEdges(pid: pid_t) -> CursorEdges? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        guard let field = element(application, kAXFocusedUIElementAttribute) else { return nil }
        let node = AXNode(field)
        guard !ScreenContextPolicy.isSecure(role: node.role, subrole: node.subrole), let role = node.role else { return nil }
        // A WebKit editor (Mail's compose, a rich editor in Safari): the
        // cursor is a text marker, not a range.
        if role == "AXWebArea" { return markerEdges(field) }
        guard ScreenContextPolicy.textRoles.contains(role) || settable(field, kAXValueAttribute),
              let selection = range(field, kAXSelectedTextRangeAttribute), selection.location >= 0
        else { return nil }
        let start = selection.location
        let end = selection.location + max(0, selection.length)
        if let count = number(field, kAXNumberOfCharactersAttribute), end <= count,
           let edges = edges(field, start: start, end: end, count: count) {
            return edges
        }
        // No character count, or no text by range: the value itself, if it
        // is short enough to ask for.
        guard (number(field, kAXNumberOfCharactersAttribute) ?? 0) <= 20_000,
              let value = string(field, kAXValueAttribute) as NSString?, end <= value.length
        else { return nil }
        let beforeStart = max(0, start - CursorEdges.readBefore)
        return CursorEdges(
            before: value.substring(with: NSRange(location: beforeStart, length: start - beforeStart)),
            after: value.substring(with: NSRange(location: end, length: min(CursorEdges.readAfter, value.length - end))))
    }

    /// The characters before `start` and after `end` in a field of `count`
    /// characters, asked for by range.
    private func edges(_ field: AXUIElement, start: Int, end: Int, count: Int) -> CursorEdges? {
        let beforeStart = max(0, start - CursorEdges.readBefore)
        let afterLength = min(CursorEdges.readAfter, count - end)
        guard let before = start == beforeStart ? "" : text(field, in: CFRange(location: beforeStart, length: start - beforeStart)),
              let after = afterLength == 0 ? "" : text(field, in: CFRange(location: end, length: afterLength))
        else { return nil }
        return CursorEdges(before: before, after: after)
    }

    /// The edges in a WebKit web area, all in text markers (its string by
    /// range counts differently): the selection's two ends, and the markers
    /// a few characters before and after them.
    private func markerEdges(_ area: AXUIElement) -> CursorEdges? {
        var selected: CFTypeRef?
        var last: CFTypeRef?
        guard AXUIElementCopyAttributeValue(area, "AXSelectedTextMarkerRange" as CFString, &selected) == .success,
              let selected, CFGetTypeID(selected) == AXTextMarkerRangeGetTypeID(),
              AXUIElementCopyAttributeValue(area, "AXEndTextMarker" as CFString, &last) == .success,
              let last, CFGetTypeID(last) == AXTextMarkerGetTypeID()
        else { return nil }
        // The types are checked above.
        let range = selected as! AXTextMarkerRange
        let startMarker = AXTextMarkerRangeCopyStartMarker(range)
        let endMarker = AXTextMarkerRangeCopyEndMarker(range)
        guard let start = parameterized(area, "AXIndexForTextMarker", startMarker) as? NSNumber,
              let end = parameterized(area, "AXIndexForTextMarker", endMarker) as? NSNumber,
              let count = parameterized(area, "AXIndexForTextMarker", last) as? NSNumber,
              let from = marker(area, at: max(0, start.intValue - CursorEdges.readBefore)),
              let to = marker(area, at: min(count.intValue, end.intValue + CursorEdges.readAfter)),
              let before = parameterized(area, "AXStringForTextMarkerRange",
                                         AXTextMarkerRangeCreate(nil, from, startMarker)) as? String,
              let after = parameterized(area, "AXStringForTextMarkerRange",
                                        AXTextMarkerRangeCreate(nil, endMarker, to)) as? String
        else { return nil }
        return CursorEdges(before: before, after: after)
    }

    private func marker(_ area: AXUIElement, at index: Int) -> AXTextMarker? {
        guard let value = parameterized(area, "AXTextMarkerForIndex", NSNumber(value: index)),
              CFGetTypeID(value) == AXTextMarkerGetTypeID() else { return nil }
        return (value as! AXTextMarker)  // the type is checked above
    }

    private func parameterized(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, parameter, &result) == .success
        else { return nil }
        return result
    }

    /// Part of a field's text, by UTF-16 range (as Accessibility counts).
    private func text(_ field: AXUIElement, in range: CFRange) -> String? {
        var wanted = range
        guard let value = AXValueCreate(.cfRange, &wanted) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            field, kAXStringForRangeParameterizedAttribute as CFString, value, &result) == .success else { return nil }
        return result as? String
    }

    private func read(pid: pid_t, appName: String?, bundleIdentifier: String?, deadline: DispatchTime) -> ScreenContext? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.messagingTimeout)
        exposeWebContent(application, pid: pid, bundleIdentifier: bundleIdentifier)

        // A password field in front: read nothing at all.
        let focused = element(application, kAXFocusedUIElementAttribute)
        if let focused {
            let node = AXNode(focused)
            if ScreenContextPolicy.isSecure(role: node.role, subrole: node.subrole) { return nil }
        }
        var context = ScreenContext(appName: appName)
        if let focused { readField(focused, into: &context) }
        guard let window = element(application, kAXFocusedWindowAttribute) else {
            return context.isEmpty ? nil : context
        }
        context.windowTitle = string(window, kAXTitleAttribute).map(ScreenTextWalk.normalized)
        let walked = ScreenTextWalk.read(
            root: AXNode(window), draft: context.draft,
            pastDeadline: { DispatchTime.now() >= deadline })
        context.visibleText = walked.visibleText
            .filter { $0 != context.windowTitle }  // the title bar's text, kept once as the title
        context.conversation = walked.conversation
        return context.isEmpty ? nil : context
    }

    /// The focused field's text near the cursor, and its selection.
    private func readField(_ field: AXUIElement, into context: inout ScreenContext) {
        let node = AXNode(field)
        guard let role = node.role, ScreenContextPolicy.textRoles.contains(role) || settable(field, kAXValueAttribute)
        else { return }
        context.selection = string(field, kAXSelectedTextAttribute) ?? ""
        let around = 1_500
        if let count = number(field, kAXNumberOfCharactersAttribute), count > around * 2,
           let range = range(field, kAXSelectedTextRangeAttribute) {
            // A long document: only the text before and just after the cursor.
            let start = max(0, range.location - around)
            let end = min(count, range.location + range.length + around / 3)
            var wanted = CFRange(location: start, length: end - start)
            if let value = AXValueCreate(.cfRange, &wanted) {
                var result: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    field, kAXStringForRangeParameterizedAttribute as CFString, value, &result) == .success {
                    context.draft = (result as? String) ?? ""
                }
            }
        } else if let count = number(field, kAXNumberOfCharactersAttribute), count > around * 2 {
            return  // long, and no cursor to read around
        } else {
            context.draft = string(field, kAXValueAttribute) ?? ""
        }
    }

    /// Electron and Chromium apps (Slack, Claude, Discord, VS Code, Chrome)
    /// build their web content's tree only when asked. Asked once per process.
    private func exposeWebContent(_ application: AXUIElement, pid: pid_t, bundleIdentifier: String?) {
        guard !enabledProcesses.contains(pid) else { return }
        enabledProcesses.insert(pid)
        let manual = AXUIElementSetAttributeValue(application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // Chromium browsers answer the older switch. It is not set for other
        // apps: AppKit apps slow their window animations while it is on.
        if manual != .success, Self.isChromiumBrowser(bundleIdentifier) {
            AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    private static func isChromiumBrowser(_ bundleIdentifier: String?) -> Bool {
        guard let id = bundleIdentifier?.lowercased() else { return false }
        return ["com.google.chrome", "org.chromium.chromium", "com.brave.browser", "com.microsoft.edgemac",
                "com.vivaldi.vivaldi", "company.thebrowser.browser", "com.operasoftware.opera"]
            .contains { id.hasPrefix($0) }
    }

    // MARK: - Accessibility values

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let found = value as! AXUIElement  // the type is checked above
        AXUIElementSetMessagingTimeout(found, Self.messagingTimeout)
        return found
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func number(_ element: AXUIElement, _ attribute: String) -> Int? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return (value as? NSNumber)?.intValue
    }

    private func range(_ element: AXUIElement, _ attribute: String) -> CFRange? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil  // type checked above
    }

    private func settable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }
}

/// A real Accessibility element for `ScreenTextWalk`. Nothing is asked of
/// the app until the walk visits the element: then its role, subrole and
/// identifier (one call), its children, and its value only for text roles
/// (never for a secure field); inside Messages' transcript only, each
/// message's description and position (`MessagesTranscript`).
private final class AXNode: ScreenTreeNode {
    let element: AXUIElement
    private var fetched = false
    private var cachedRole: String?
    private var cachedSubrole: String?
    private var cachedIdentifier: String?

    init(_ element: AXUIElement) {
        self.element = element
    }

    var role: String? { fetch(); return cachedRole }
    var subrole: String? { fetch(); return cachedSubrole }
    var identifier: String? { fetch(); return cachedIdentifier }

    private func fetch() {
        guard !fetched else { return }
        fetched = true
        AXUIElementSetMessagingTimeout(element, ScreenContextReader.messagingTimeout)
        var values: CFArray?
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
                == .success, let list = values as? [Any], list.count == 3 else { return }
        cachedRole = list[0] as? String
        cachedSubrole = list[1] as? String
        cachedIdentifier = list[2] as? String
    }

    func label() -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXDescriptionAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func horizontalSpan() -> ClosedRange<Double>? {
        var values: CFArray?
        let names = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
                == .success, let list = values as? [Any], list.count == 2 else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        // Each value is checked to be an AXValue of the right kind before it is read.
        guard CFGetTypeID(list[0] as CFTypeRef) == AXValueGetTypeID(), CFGetTypeID(list[1] as CFTypeRef) == AXValueGetTypeID(),
              AXValueGetValue(list[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(list[1] as! AXValue, .cgSize, &size), size.width > 0
        else { return nil }
        return Double(origin.x)...Double(origin.x + size.width)
    }

    func text() -> String? {
        guard !ScreenContextPolicy.isSecure(role: role, subrole: subrole) else { return nil }
        // A long text area that is not the focused field (another editor
        // pane, say) is left out rather than copied whole.
        if role == "AXTextArea" {
            var count: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count) == .success,
               let count = count as? NSNumber, count.intValue > 4_000 { return nil }
        }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func children() -> [AXNode] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list.map(AXNode.init)
    }
}
