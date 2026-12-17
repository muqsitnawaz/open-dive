import AppKit
import ApplicationServices
import Foundation

// Warm Accessibility tree for one app: cached nodes, a label index, revisions,
// and incremental subtree refresh that emits diff lines. Main thread only.

func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

struct Key: Hashable {
    let el: AXUIElement
    func hash(into h: inout Hasher) { h.combine(CFHash(el)) }
    static func == (a: Key, b: Key) -> Bool { CFEqual(a.el, b.el) }
}

private let attrs = [
    "AXRole", "AXSubrole", "AXTitle", "AXDescription", "AXValue",
    "AXIdentifier", "AXPosition", "AXSize", "AXChildren", "AXEnabled",
] as CFArray
private let verifyAttrs = ["AXRole", "AXPosition", "AXSize"] as CFArray

// Containers with no label are flattened when rendering for a model.
private let structuralRoles: Set<String> = [
    "AXGroup", "AXUnknown", "AXSplitGroup", "AXScrollArea", "AXLayoutArea",
    "AXLayoutItem", "AXGenericElement", "AXSection",
]

/// One batched IPC per element. Missing attributes come back as nil.
func fetchAttrs(_ el: AXUIElement, _ names: CFArray = attrs) -> [AnyObject?]? {
    var out: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(el, names, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
    guard err == .success, let arr = out as NSArray? else { return nil }
    return arr.map { v -> AnyObject? in
        let o = v as AnyObject
        if CFGetTypeID(o) == AXValueGetTypeID(), AXValueGetType(o as! AXValue) == .axError { return nil }
        return o
    }
}

private func str(_ v: AnyObject?, max: Int = 80) -> String {
    guard let v else { return "" }
    var s: String
    if let x = v as? String { s = x } else if let n = v as? NSNumber { s = n.stringValue } else { return "" }
    s = s.replacingOccurrences(of: "\n", with: " ")
    return s.count > max ? String(s.prefix(max)) + "..." : s
}

private func point(_ v: AnyObject?) -> CGPoint {
    var p = CGPoint.zero
    if let v, CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    return p
}

private func size(_ v: AnyObject?) -> CGSize {
    var s = CGSize.zero
    if let v, CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return s
}

final class Node {
    let id: Int
    let el: AXUIElement
    var role = "", subrole = "", title = "", desc = "", value = "", ident = ""
    var frame = CGRect.zero
    var enabled = true
    var children: [Int] = []
    var parent: Int?
    var depth = 0

    init(id: Int, el: AXUIElement) { self.id = id; self.el = el }

    var label: String {
        for s in [title, desc, value, ident] where !s.isEmpty { return s }
        return ""
    }

    var frameText: String {
        "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
    }

    var line: String { "\(id) \(role) \"\(label)\" @\(frameText)" }

    /// Applies fetched attributes, returns a description of what changed.
    func apply(_ v: [AnyObject?]) -> String? {
        let n = (str(v[0]), str(v[1]), str(v[2]), str(v[3]), str(v[4]), str(v[5]))
        let f = CGRect(origin: point(v[6]), size: size(v[7]))
        let en = (v[9] as? NSNumber)?.boolValue ?? true
        var changes: [String] = []
        if n.2 != title { changes.append("title: \"\(title)\" -> \"\(n.2)\"") }
        if n.3 != desc { changes.append("desc: \"\(desc)\" -> \"\(n.3)\"") }
        if n.4 != value { changes.append("value: \"\(value)\" -> \"\(n.4)\"") }
        if f.integral != frame.integral { changes.append("frame: \(frameText) -> \(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))") }
        if en != enabled { changes.append("enabled: \(enabled) -> \(en)") }
        (role, subrole, title, desc, value, ident) = n
        frame = f
        enabled = en
        return changes.isEmpty ? nil : changes.joined(separator: ", ")
    }
}

final class AXTree {
    let pid: pid_t
    let name: String
    let app: AXUIElement
    private(set) var nodes: [Int: Node] = [:]
    private var byKey: [Key: Int] = [:]
    /// When set, render, find and ref targets are confined to this element's subtree,
    /// for example one window, so an agent cannot act on the user's other windows.
    var scopeEl: AXUIElement?
    var scopeId: Int? { scopeEl.flatMap { byKey[Key(el: $0)] } }
    /// Fails closed: once a scope is set, a vanished scope window matches nothing.
    var scopeLost: Bool { scopeEl != nil && scopeId == nil }
    func inScope(_ id: Int) -> Bool {
        guard scopeEl != nil else { return true }
        return scopeId.map { isDescendant(id, of: $0) } ?? false
    }
    private var labelIndex: [String: Set<Int>] = [:]
    private var nextId = 1
    private(set) var rootId = 0
    private(set) var revision = 0
    var maxChildren = 400
    var maxDepth = 64
    var maxNodes = 40000

    /// Diff lines not yet consumed by a client, tagged with revision.
    private(set) var pending: [(rev: Int, line: String)] = []
    var diffBudget = 40

    // Notification handling and timing.
    private var observer: AXObserver?
    private var dirty: Set<Int> = [], dirtyAttrsOnly: Set<Int> = []
    private var firstDirtyAt: UInt64 = 0
    private var flushScheduled = false
    var coalesceMs = 8
    private(set) var notifications = 0
    private(set) var lastNotifyAt: UInt64 = 0
    private(set) var flushes: [(latencyUs: Double, workUs: Double, lines: Int)] = []
    private(set) var lastWalkVisited = 0

    init(pid: pid_t, name: String) {
        self.pid = pid
        self.name = name
        self.app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
    }

    /// Chromium and Electron only build their web AX tree when asked.
    func enableWebAccessibility() {
        // AXEnhancedUserInterface also works but slows window animations, so it is the fallback.
        if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) != .success {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    // MARK: Walk

    /// Full cold walk. Returns elapsed microseconds.
    @discardableResult
    func build() -> Double {
        let t0 = nowNs()
        nodes.removeAll(); byKey.removeAll(); labelIndex.removeAll(); pending.removeAll()
        var lines: [String] = []
        var visited = Set<Int>()
        rootId = walk(app, parent: nil, depth: 0, visited: &visited, diff: &lines) ?? 0
        lastWalkVisited = visited.count
        revision += 1
        return Double(nowNs() - t0) / 1000
    }

    private func walk(_ el: AXUIElement, parent: Int?, depth: Int, visited: inout Set<Int>, diff: inout [String]) -> Int? {
        guard nodes.count < maxNodes, let v = fetchAttrs(el) else { return nil }
        let key = Key(el: el)
        let node: Node
        if let id = byKey[key], let existing = nodes[id] {
            node = existing
            let oldLabel = node.label
            if let change = node.apply(v) { diff.append("~ \(node.id) \(node.role) \"\(node.label)\" \(change)") }
            if oldLabel != node.label { unindex(node.id, oldLabel); index(node) }
        } else {
            node = Node(id: nextId, el: el)
            nextId += 1
            _ = node.apply(v)
            nodes[node.id] = node
            byKey[key] = node.id
            index(node)
            diff.append("+ \(node.line)")
        }
        guard visited.insert(node.id).inserted else { return node.id }
        node.parent = parent
        node.depth = depth
        var kids: [Int] = []
        // Closed menus hang off every menu bar item; skip them, they are not on screen.
        if depth < maxDepth, node.role != "AXMenuBarItem", let raw = v[8] as? NSArray {
            for c in raw.prefix(maxChildren) {
                if let cid = walk(c as! AXUIElement, parent: node.id, depth: depth + 1, visited: &visited, diff: &diff) {
                    kids.append(cid)
                }
            }
        }
        node.children = kids
        return node.id
    }

    private func subtreeIds(_ id: Int, into out: inout Set<Int>) {
        guard let n = nodes[id], out.insert(id).inserted else { return }
        for c in n.children { subtreeIds(c, into: &out) }
    }

    /// Re-walk one subtree against the cache. Emits +, -, ~ lines. Returns the lines.
    @discardableResult
    func refresh(_ id: Int) -> [String] {
        guard let n = nodes[id] else { return [] }
        var old = Set<Int>()
        subtreeIds(id, into: &old)
        var visited = Set<Int>()
        var lines: [String] = []
        let newId = walk(n.el, parent: n.parent, depth: n.depth, visited: &visited, diff: &lines)
        lastWalkVisited = visited.count
        for gone in old.subtracting(visited) {
            if let g = nodes[gone] { lines.append("- \(g.id) \(g.role) \"\(g.label)\""); remove(g) }
        }
        if newId == nil, let p = n.parent, let parent = nodes[p] {
            parent.children.removeAll { $0 == id }
        }
        commit(lines)
        return lines
    }

    /// Attribute-only refresh for value and title changes.
    func refreshAttrs(_ id: Int) -> [String] {
        guard let n = nodes[id] else { return [] }
        guard let v = fetchAttrs(n.el) else { return refreshParent(of: id) }
        let oldLabel = n.label
        var lines: [String] = []
        if let change = n.apply(v) { lines.append("~ \(n.id) \(n.role) \"\(n.label)\" \(change)") }
        if oldLabel != n.label { unindex(n.id, oldLabel); index(n) }
        commit(lines)
        return lines
    }

    private func refreshParent(of id: Int) -> [String] {
        guard let p = nodes[id]?.parent else { return [] }
        return refresh(p)
    }

    private func commit(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        revision += 1
        for l in lines { pending.append((revision, l)) }
        if pending.count > 5000 { pending.removeFirst(pending.count - 5000) }
    }

    private func remove(_ n: Node) {
        unindex(n.id, n.label)
        byKey.removeValue(forKey: Key(el: n.el))
        nodes.removeValue(forKey: n.id)
    }

    private func index(_ n: Node) {
        let l = n.label.lowercased()
        if !l.isEmpty { labelIndex[l, default: []].insert(n.id) }
    }

    private func unindex(_ id: Int, _ label: String) {
        let l = label.lowercased()
        guard !l.isEmpty else { return }
        labelIndex[l]?.remove(id)
        if labelIndex[l]?.isEmpty == true { labelIndex.removeValue(forKey: l) }
    }

    // MARK: Diffs for the model

    /// Pending diff lines since a revision, capped to a line budget.
    func diff(since rev: Int, budget: Int? = nil) -> [String] {
        let b = budget ?? diffBudget
        let lines = pending.filter { $0.rev > rev }.map(\.line)
        if lines.count <= b { return lines }
        return Array(lines.prefix(b)) + ["... \(lines.count - b) more lines, budget \(b)"]
    }

    /// Pruned, LM-readable rendering. Unlabeled structural containers are flattened
    /// and subtrees with no labeled element at all are dropped.
    func render(budget: Int = 200) -> [String] {
        var labeled: [Int: Bool] = [:]
        func hasLabel(_ id: Int) -> Bool {
            if let v = labeled[id] { return v }
            guard let n = nodes[id] else { return false }
            let v = !n.label.isEmpty || n.children.contains { hasLabel($0) }
            labeled[id] = v
            return v
        }
        var out: [String] = []
        func visit(_ id: Int, _ indent: Int) {
            guard out.count < budget, let n = nodes[id], hasLabel(id) else { return }
            let keep = !(n.label.isEmpty && structuralRoles.contains(n.role)) && n.frame.width * n.frame.height > 0
            if keep { out.append(String(repeating: " ", count: indent * 2) + n.line) }
            for c in n.children { visit(c, keep ? indent + 1 : indent) }
        }
        if scopeLost { return ["scope window is gone"] }
        visit(scopeId ?? rootId, 0)
        return out
    }

    // MARK: Targeted query

    struct Hit {
        let node: Node
        let lookupUs: Double
        let verifyUs: Double
        let fresh: Bool
    }

    private func roleMatches(_ n: Node, _ role: String?) -> Bool {
        guard let role, !role.isEmpty else { return true }
        let r = role.lowercased()
        let full = r.hasPrefix("ax") ? r : "ax" + r
        return n.role.lowercased() == full || n.subrole.lowercased() == full
    }

    private func rank(_ n: Node) -> Int {
        var s = 0
        if n.enabled { s += 2 }
        if n.frame.width * n.frame.height > 0 { s += 2 }
        return s
    }

    /// Cache-only lookup: exact label via index, then substring scan.
    func isDescendant(_ id: Int, of root: Int) -> Bool {
        var cur: Int? = id
        while let c = cur { if c == root { return true }; cur = nodes[c]?.parent }
        return false
    }

    func lookup(role: String?, text: String, within scope: Int? = nil) -> Node? {
        func inScope(_ n: Node) -> Bool { scope.map { isDescendant(n.id, of: $0) } ?? true }
        let t = text.lowercased()
        // `comboBox ""` names the first unlabeled element of that role, as the tree lists it.
        if t.isEmpty {
            guard role != nil else { return nil }
            return nodes.values.filter { $0.label.isEmpty && roleMatches($0, role) && inScope($0) }.min { $0.id < $1.id }
        }
        if let ids = labelIndex[t] {
            let c = ids.compactMap { nodes[$0] }.filter { roleMatches($0, role) && inScope($0) }
            if let best = c.max(by: { rank($0) < rank($1) }) { return best }
        }
        var best: Node?
        var bestScore = -1
        for n in nodes.values where roleMatches(n, role) && inScope(n) {
            let l = n.label.lowercased()
            guard !l.isEmpty, l.contains(t) else { continue }
            let s = rank(n) + (l.hasPrefix(t) ? 4 : 0) - min(l.count - t.count, 40) / 10
            if s > bestScore { best = n; bestScore = s }
        }
        return best
    }

    /// Lookup plus one live AX round trip to confirm the element still exists
    /// and to read its current frame. Stale hits refresh the parent and retry once.
    func find(role: String?, text: String, within: Int? = nil) -> Hit? {
        if scopeLost { return nil }
        let scope = within ?? scopeId
        let t0 = nowNs()
        guard var n = lookup(role: role, text: text, within: scope) else { return nil }
        let t1 = nowNs()
        var fresh = true
        if let v = fetchAttrs(n.el, verifyAttrs) {
            n.frame = CGRect(origin: point(v[1]), size: size(v[2]))
        } else {
            fresh = false
            if let p = n.parent { refresh(p) }
            guard let again = lookup(role: role, text: text, within: scope), let v = fetchAttrs(again.el, verifyAttrs) else { return nil }
            again.frame = CGRect(origin: point(v[1]), size: size(v[2]))
            n = again
        }
        let t2 = nowNs()
        return Hit(node: n, lookupUs: Double(t1 - t0) / 1000, verifyUs: Double(t2 - t1) / 1000, fresh: fresh)
    }

    // MARK: Actions

    /// Semantic press by element, no pointer movement. Returns the AX result.
    func press(_ n: Node) -> AXError { AXUIElementPerformAction(n.el, kAXPressAction as CFString) }

    /// What a click on this element would do, without a pointer: AXPress, else AXOpen
    /// (Finder sidebar cells, file icons), else select it. The action is often on a
    /// neighbour of the labeled element: a static text inside a cell, or an icon group
    /// whose image child opens. So the element is tried first, then its children, then
    /// up to three ancestors.
    func activate(_ n: Node) -> (AXError, Node, String) {
        var candidates = [n] + n.children.compactMap { nodes[$0] }
        var up = n.parent.flatMap { nodes[$0] }
        for _ in 0..<3 { guard let u = up else { break }; candidates.append(u); up = u.parent.flatMap { nodes[$0] } }
        for c in candidates where inScope(c.id) {
            var names: CFArray?
            AXUIElementCopyActionNames(c.el, &names)
            let acts = (names as? [String]) ?? []
            for a in [kAXPressAction as String, "AXOpen"] where acts.contains(a) {
                return (AXUIElementPerformAction(c.el, a as CFString), c, a)
            }
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(c.el, "AXSelected" as CFString, &settable) == .success, settable.boolValue {
                return (AXUIElementSetAttributeValue(c.el, "AXSelected" as CFString, kCFBooleanTrue), c, "AXSelected")
            }
        }
        return (.actionUnsupported, n, "none")
    }

    // MARK: Change notifications

    static let watched = [
        kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification,
        kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification, kAXValueChangedNotification,
        kAXTitleChangedNotification, kAXCreatedNotification, kAXLayoutChangedNotification,
        kAXSelectedChildrenChangedNotification, kAXRowCountChangedNotification,
        kAXMenuOpenedNotification, kAXMenuClosedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification,
    ]

    func observe() -> Bool {
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, el, name, refcon in
            guard let refcon else { return }
            Unmanaged<AXTree>.fromOpaque(refcon).takeUnretainedValue().notified(el, name as String)
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let obs else { return false }
        let me = Unmanaged.passUnretained(self).toOpaque()
        var ok = 0
        for n in AXTree.watched where AXObserverAddNotification(obs, app, n as CFString, me) == .success { ok += 1 }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
        return ok > 0
    }

    /// Nearest cached ancestor for an element we have not seen yet.
    private func knownAncestor(_ el: AXUIElement) -> Int? {
        var cur: AXUIElement? = el
        for _ in 0..<16 {
            guard let c = cur else { return nil }
            if let id = byKey[Key(el: c)] { return id }
            var p: CFTypeRef?
            guard AXUIElementCopyAttributeValue(c, "AXParent" as CFString, &p) == .success, let p else { return nil }
            cur = (p as! AXUIElement)
        }
        return nil
    }

    private func notified(_ el: AXUIElement, _ name: String) {
        notifications += 1
        lastNotifyAt = nowNs()
        let known = byKey[Key(el: el)]
        switch name {
        case kAXValueChangedNotification, kAXTitleChangedNotification:
            if let id = known { dirtyAttrsOnly.insert(id) } else if let a = knownAncestor(el) { dirty.insert(a) }
        case kAXUIElementDestroyedNotification:
            if let id = known, let p = nodes[id]?.parent { dirty.insert(p) }
        case kAXFocusedUIElementChangedNotification:
            return // focus moves change no structure; the next query reads the cache
        default:
            if let id = known { dirty.insert(id) } else if let a = knownAncestor(el) { dirty.insert(a) } else { dirty.insert(rootId) }
        }
        if firstDirtyAt == 0 { firstDirtyAt = nowNs() }
        if !flushScheduled {
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(coalesceMs)) { [weak self] in self?.flush() }
        }
    }

    /// Applies coalesced dirty marks. Drops marks covered by a dirty ancestor.
    func flush() {
        flushScheduled = false
        guard !dirty.isEmpty || !dirtyAttrsOnly.isEmpty else { firstDirtyAt = 0; return }
        let t0 = nowNs()
        func ancestorDirty(_ id: Int) -> Bool {
            var p = nodes[id]?.parent
            while let x = p { if dirty.contains(x) { return true }; p = nodes[x]?.parent }
            return false
        }
        var lines = 0
        let roots = dirty.filter { !ancestorDirty($0) }
        for id in roots { lines += refresh(id).count }
        for id in dirtyAttrsOnly where !dirty.contains(id) && !ancestorDirty(id) { lines += refreshAttrs(id).count }
        dirty.removeAll(); dirtyAttrsOnly.removeAll()
        let t1 = nowNs()
        flushes.append((Double(t1 - firstDirtyAt) / 1000, Double(t1 - t0) / 1000, lines))
        if flushes.count > 2000 { flushes.removeFirst(1000) }
        firstDirtyAt = 0
    }
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
}

func fmtMs(_ us: Double) -> String { String(format: "%.3fms", us / 1000) }
