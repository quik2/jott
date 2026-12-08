import AppKit
import ApplicationServices
import os

private let screenContextLog = OSLog(subsystem: AppName.bundleIdentifier, category: "screen-context")

/// Reads "what's on screen" in the app the user dictates into, through the
/// Accessibility permission Jot already has for pasting (never Screen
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
    /// Jot or a password manager. Main thread.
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

    // MARK: - On the queue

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
        context.visibleText = ScreenTextWalk.visibleText(
            root: AXNode(window), draft: context.draft,
            pastDeadline: { DispatchTime.now() >= deadline })
            .filter { $0 != context.windowTitle }  // the title bar's text, kept once as the title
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
/// the app until the walk visits the element: then its role and subrole (one
/// call), its children, and its value only for text roles (never for a
/// secure field).
private final class AXNode: ScreenTreeNode {
    let element: AXUIElement
    private var fetched = false
    private var cachedRole: String?
    private var cachedSubrole: String?

    init(_ element: AXUIElement) {
        self.element = element
    }

    var role: String? { fetch(); return cachedRole }
    var subrole: String? { fetch(); return cachedSubrole }

    private func fetch() {
        guard !fetched else { return }
        fetched = true
        AXUIElementSetMessagingTimeout(element, ScreenContextReader.messagingTimeout)
        var values: CFArray?
        let names = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(element, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
                == .success, let list = values as? [Any], list.count == 2 else { return }
        cachedRole = list[0] as? String
        cachedSubrole = list[1] as? String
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
