import ApplicationServices
import AppKit

/// Thin wrapper over AXUIElement.
public struct AXElement {
    public let ref: AXUIElement
    public init(_ ref: AXUIElement) { self.ref = ref }

    public static var systemWide: AXElement { AXElement(AXUIElementCreateSystemWide()) }
    public static func app(pid: pid_t) -> AXElement { AXElement(AXUIElementCreateApplication(pid)) }

    public static var trusted: Bool { AXIsProcessTrusted() }
    /// Prompts the user (system dialog) if not trusted.
    public static func requestTrust() -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    @discardableResult
    public func set(_ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(ref, name as CFString, value) == .success
    }

    /// Chromium/Electron only build the web content AX tree once an assistive client asks for it.
    public func enableChromiumAccessibility() {
        set("AXManualAccessibility", kCFBooleanTrue)
        set("AXEnhancedUserInterface", kCFBooleanTrue)
    }

    public func attr<T>(_ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &v) == .success, let v else { return nil }
        return v as? T
    }
    public func element(_ name: String) -> AXElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &v) == .success, let v else { return nil }
        guard CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXElement(v as! AXUIElement)
    }
    public func elements(_ name: String) -> [AXElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, name as CFString, &v) == .success, let arr = v as? [AXUIElement] else { return [] }
        return arr.map(AXElement.init)
    }
    public var string: (String) -> String? { { self.attr($0) } }

    public var role: String? { attr(kAXRoleAttribute) }
    public var subrole: String? { attr(kAXSubroleAttribute) }
    public var title: String? { attr(kAXTitleAttribute) }
    public var value: Any? { attr(kAXValueAttribute) }
    public var valueString: String? {
        guard let v = value else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let u = v as? URL { return u.absoluteString }
        return nil
    }
    public var description: String? { attr(kAXDescriptionAttribute) }
    public var selectedText: String? { attr(kAXSelectedTextAttribute) }
    public var children: [AXElement] { elements(kAXChildrenAttribute) }
    public var focusedWindow: AXElement? { element(kAXFocusedWindowAttribute) }
    public var focusedElement: AXElement? { element(kAXFocusedUIElementAttribute) }
    public var isSecure: Bool { subrole == (kAXSecureTextFieldSubrole as String) }
    public var urlString: String? {
        if let u: URL = attr(kAXURLAttribute) { return u.absoluteString }
        if let s: String = attr(kAXURLAttribute) { return s }
        if let u: URL = attr(kAXDocumentAttribute) { return u.absoluteString }
        if let s: String = attr(kAXDocumentAttribute) { return s }
        return nil
    }
    public var pid: pid_t? {
        var p: pid_t = 0
        return AXUIElementGetPid(ref, &p) == .success ? p : nil
    }

    /// Walk up parents until a window is found.
    public func window() -> AXElement? {
        var cur: AXElement? = self
        var hops = 0
        while let c = cur, hops < 30 {
            if c.role == (kAXWindowRole as String) { return c }
            cur = c.element(kAXParentAttribute); hops += 1
        }
        return nil
    }

    /// Depth-first search for the first descendant matching `pred`, bounded by node budget.
    public func find(maxNodes: Int = 2000, _ pred: (AXElement) -> Bool) -> AXElement? {
        var stack = [self]; var seen = 0
        while let e = stack.popLast(), seen < maxNodes {
            seen += 1
            if pred(e) { return e }
            stack.append(contentsOf: e.children.reversed())
        }
        return nil
    }

    /// Breadth-first search (shallow targets like AXWebArea are found before deep tab strips exhaust the budget).
    public func findBFS(maxNodes: Int = 4000, _ pred: (AXElement) -> Bool) -> AXElement? {
        var queue = [self]; var i = 0
        while i < queue.count, i < maxNodes {
            let e = queue[i]; i += 1
            if pred(e) { return e }
            queue.append(contentsOf: e.children)
        }
        return nil
    }

    /// Nearest ancestor (or self) with the given role.
    public func ancestor(role want: String) -> AXElement? {
        var cur: AXElement? = self; var hops = 0
        while let c = cur, hops < 40 {
            if c.role == want { return c }
            cur = c.element(kAXParentAttribute); hops += 1
        }
        return nil
    }

    /// Browser URL: look for the web area's document/URL below the window.
    public func webURL(maxNodes: Int = 1500) -> String? {
        if let web = findBFS(maxNodes: maxNodes, { $0.role == "AXWebArea" }) {
            if let u = web.urlString { return u }
        }
        return nil
    }

    /// Collect visible text under this element: titles, values, descriptions of leaf-ish nodes.
    /// Secure text fields are skipped. Bounded by nodes and bytes.
    public func visibleText(maxNodes: Int = 1500, maxBytes: Int = 16_000) -> String {
        var out: [String] = []; var bytes = 0; var seen = 0
        var stack = [self]
        let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXHeading", "AXLink", "AXButton",
                                      "AXMenuItem", "AXCell", "AXRow", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox"]
        while let e = stack.popLast(), seen < maxNodes, bytes < maxBytes {
            seen += 1
            if e.isSecure { continue }
            let role = e.role ?? ""
            if textRoles.contains(role) || role == "AXWebArea" || role == "AXGroup" {
                var piece = ""
                if textRoles.contains(role) {
                    piece = e.valueString ?? ""
                    if piece.isEmpty { piece = e.title ?? e.description ?? "" }
                }
                let p = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty, out.last != p { out.append(p); bytes += p.utf8.count }
            }
            // AXTextArea values already contain their content; don't descend.
            if role == "AXTextArea" || role == "AXTextField" { continue }
            stack.append(contentsOf: e.children.reversed())
        }
        return out.joined(separator: "\n")
    }
}
