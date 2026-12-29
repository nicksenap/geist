import Foundation

/// Turns the focus timeline into episodes. Deterministic; no model.
/// A focus event means "switched to this window"; a quiet stretch is dwell, not absence. So episodes break only on
/// long gaps (likely away from the machine) or when the topic changes and the new topic holds for a while.
public enum Segmenter {
    public static let gap: TimeInterval = 30 * 60
    public static let minEpisode: TimeInterval = 60

    /// Coarse topic key for a focus event: repo/PR/channel/doc id when present, else host, else app+title stem.
    static func topicKey(_ f: FocusEvent) -> String {
        if let u = f.url, let e = Extractor.primaryEntity(url: u, title: f.windowTitle) { return e.key }
        if let u = f.url, let host = URL(string: u)?.host { return "host:" + host }
        let stem = f.windowTitle.split(whereSeparator: { "—–-|·:".contains($0) }).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? f.windowTitle
        return f.bundleID + ":" + stem.lowercased().prefix(40)
    }

    public static func segment(_ events: [FocusEvent], now: Date = Date()) -> [Episode] {
        let evs = events.sorted { $0.ts < $1.ts }
        guard !evs.isEmpty else { return [] }
        var out: [Episode] = []
        var cur: [FocusEvent] = [evs[0]]
        func flush(end: Date) {
            guard let first = cur.first else { return }
            let e = build(cur, end: end)
            if e.duration >= minEpisode || cur.count >= 3 { out.append(e) } else if let last = out.last, first.ts.timeIntervalSince(last.end) < gap {
                // too short to stand alone: fold into previous
                out[out.count - 1] = merge(last, e)
            } else { out.append(e) }
            cur = []
        }
        for (i, f) in evs.enumerated().dropFirst() {
            let prev = evs[i - 1]
            if f.ts.timeIntervalSince(prev.ts) > gap { flush(end: prev.ts.addingTimeInterval(min(gap, 60))); cur = [f]; continue }
            cur.append(f)
        }
        flush(end: min(now, evs.last!.ts.addingTimeInterval(60)))
        // second pass: split long episodes on sustained topic change
        return out.flatMap { splitOnTopic($0, events: evs) }
    }

    static func build(_ evs: [FocusEvent], end: Date) -> Episode {
        // time share per bundle/title: dwell = time until next event
        var appDwell: [String: TimeInterval] = [:], titleDwell: [String: TimeInterval] = [:]
        var urls: [String] = []
        for (i, f) in evs.enumerated() {
            let next = i + 1 < evs.count ? evs[i + 1].ts : end
            let d = max(1, next.timeIntervalSince(f.ts))
            appDwell[f.bundleID, default: 0] += d
            titleDwell[cleanTitle(f.windowTitle), default: 0] += d
            if let u = f.url, !urls.contains(u), !u.hasPrefix("chrome://") { urls.append(u) }
        }
        let apps = appDwell.sorted { $0.value > $1.value }.map { $0.key }
        let title = titleDwell.filter { !$0.key.isEmpty && $0.key != "[redacted]" }.max { $0.value < $1.value }?.key ?? (evs.first?.app ?? "Activity")
        return Episode(start: evs.first!.ts, end: end, title: title, apps: apps, urls: Array(urls.prefix(30)), focusCount: evs.count)
    }

    static func merge(_ a: Episode, _ b: Episode) -> Episode {
        var m = a; m.end = max(a.end, b.end); m.focusCount += b.focusCount
        for u in b.urls where !m.urls.contains(u) { m.urls.append(u) }
        for app in b.apps where !m.apps.contains(app) { m.apps.append(app) }
        return m
    }

    /// Split an episode when the topic key changes and the new topic holds for ≥ 3 min.
    static func splitOnTopic(_ e: Episode, events: [FocusEvent]) -> [Episode] {
        let evs = events.filter { $0.ts >= e.start && $0.ts <= e.end }
        guard evs.count >= 4, e.duration > 10 * 60 else { return [e] }
        var parts: [[FocusEvent]] = [[evs[0]]]
        var topic = topicKey(evs[0])
        var i = 1
        while i < evs.count {
            let k = topicKey(evs[i])
            if k != topic {
                // does the new topic persist ≥ 3 min (ignoring brief returns)?
                let start = evs[i].ts
                var j = i; var sameTopicTime: TimeInterval = 0
                while j < evs.count, evs[j].ts.timeIntervalSince(start) < 3 * 60 {
                    let next = j + 1 < evs.count ? evs[j + 1].ts : e.end
                    if topicKey(evs[j]) == k { sameTopicTime += next.timeIntervalSince(evs[j].ts) }
                    j += 1
                }
                if sameTopicTime >= 2 * 60 { parts.append([evs[i]]); topic = k; i += 1; continue }
            }
            parts[parts.count - 1].append(evs[i]); i += 1
        }
        guard parts.count > 1 else { return [e] }
        return parts.enumerated().map { idx, p in build(p, end: idx + 1 < parts.count ? parts[idx + 1][0].ts : e.end) }
    }

    /// "general (Channel) - Acme - Slack - High memory usage - 808 MB - Google Chrome - Jo (Work)" → "general (Channel) - Acme - Slack"
    public static func cleanTitle(_ t: String) -> String {
        var s = t
        // Chrome profile suffix: " - Jo (Work)", " - Person 1 (Default)"
        if let r = s.range(of: #" - [^-]{1,40} \((Work|Personal|Default|Profile \d+|[A-Za-z]+)\)$"#, options: .regularExpression) { s.removeSubrange(r) }
        for junk in [" - Google Chrome", " — Mozilla Firefox", " - Safari", " - Brave", " - Microsoft Edge", " - Arc"] { s = s.replacingOccurrences(of: junk, with: "") }
        if let r = s.range(of: #" - High memory usage - \d+(\.\d+)? [MG]B"#, options: .regularExpression) { s.removeSubrange(r) }
        return s.trimmingCharacters(in: .whitespaces)
    }
}
