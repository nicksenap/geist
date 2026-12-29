import Testing
import Foundation
@testable import GeistCore

private func tempStore() throws -> Store {
    try Store(path: FileManager.default.temporaryDirectory.appendingPathComponent("geist-test-\(UUID().uuidString).db"))
}
private func ev(_ minutesAgo: Double, _ app: String, _ title: String, _ url: String? = nil, base: Date) -> FocusEvent {
    FocusEvent(ts: base.addingTimeInterval(-minutesAgo * 60), app: app, bundleID: "com.\(app.lowercased())", windowTitle: title, url: url)
}

// MARK: extractor

@Test func extractsGitHubPRRepoAndIssue() {
    let pr = Extractor.primaryEntity(url: "https://github.com/acme/widget-service/pull/385",
                                     title: "Fix login timeout on retry by octocat · Pull Request #385 · acme/widget-service - Google Chrome - Jo (Work)")
    #expect(pr?.kind == .pr); #expect(pr?.key == "github:acme/widget-service#385")
    #expect(pr?.name == "Fix login timeout on retry")
    #expect(Extractor.primaryEntity(url: "https://github.com/acme/grab", title: "x")?.kind == .repo)
    #expect(Extractor.primaryEntity(url: "https://github.com/a/b/issues/7", title: "Bug: thing · Issue #7 · a/b")?.key == "github:a/b#7")
}

@Test func extractsSlackChannelsAndSkipsNoise() {
    let ch = Extractor.primaryEntity(url: "https://app.slack.com/client/T0000/C0001", title: "general (Channel) - Acme - Slack - Google Chrome - Jo (Work)")
    #expect(ch?.kind == .channel); #expect(ch?.name == "#general"); #expect(ch?.key == "slack:C0001")
    #expect(Extractor.primaryEntity(url: "https://app.slack.com/client/T0000/activity-inbox", title: "Alex, Sam - Slack") == nil)
    #expect(Extractor.primaryEntity(url: "https://app.slack.com/client/T0000/C0002", title: "Untitled") == nil)
    let dm = Extractor.primaryEntity(url: "https://app.slack.com/client/T0000/D0AAA", title: "Alex Kim (DM) - Acme - Slack")
    #expect(dm?.kind == .person); #expect(dm?.name == "Alex Kim"); #expect(dm?.key == "person:alex kim")
}

@Test func jiraKeysButNotAcronyms() {
    #expect(Extractor.jiraKey(in: "see PROJ-1234 for details") == "PROJ-1234")
    #expect(Extractor.jiraKey(in: "fixed CVE-2026 and UTF-8") == nil)
    // model/version names are not tickets: GLM-5.3 (dot-digit follows), Llama-3 (model prefix), GPT-5
    #expect(Extractor.jiraKey(in: "Astra refused. GLM-5.3 analyzed it.") == nil)
    #expect(Extractor.jiraKey(in: "ran it on GLM-5 and Claude-4 and GPT-5") == nil)
    #expect(Extractor.jiraKey(in: "see NEOS-75 then GLM-5.3") == "NEOS-75")
    #expect(Extractor.entities(inText: "A LinkedIn post: GLM-5.3 analyzed the script; ticket DATA-412 tracks it", bundleID: "com.google.Chrome").map(\.entity.key) == ["jira:DATA-412"])
    #expect(Extractor.primaryEntity(url: "https://acme.atlassian.net/browse/PROJ-1234", title: "[PROJ-1234] Slow sync - Jira")?.kind == .ticket)
}

@Test func textEntitiesFindRefsAndSlackSenders() {
    let text = """
    Alex Kim
    10:42 AM
    hey! did we land on a date? see acme/orbit#42 and https://github.com/acme/orbit/pull/43
    Today
    9:00 AM
    """
    let found = Extractor.entities(inText: text, bundleID: "com.tinyspeck.slackmacgap")
    let keys = Set(found.map { $0.entity.key })
    #expect(keys.contains("github:acme/orbit#42")); #expect(keys.contains("github:acme/orbit#43"))
    #expect(keys.contains("person:alex kim")); #expect(!keys.contains("person:today"))
    #expect(found.first { $0.entity.key == "person:alex kim" }?.context?.contains("did we land") == true)
}

// MARK: segmenter

@Test func segmenterTreatsQuietAsDwellAndSplitsOnTopic() {
    let now = Date()
    let evs = [
        ev(60, "Chrome", "PR #385 · acme/widget-service", "https://github.com/acme/widget-service/pull/385", base: now),
        ev(58, "Chrome", "PR #385 · acme/widget-service", "https://github.com/acme/widget-service/pull/385", base: now),
        ev(50, "Terminal", "widget-service", nil, base: now),                      // 25 min in the terminal, no events = dwell
        ev(25, "Slack", "general (Channel) - Slack", "https://app.slack.com/client/T0000/C0001", base: now),
        ev(20, "Slack", "general (Channel) - Slack", "https://app.slack.com/client/T0000/C0001", base: now),
        ev(10, "Slack", "general (Channel) - Slack", "https://app.slack.com/client/T0000/C0001", base: now),
    ]
    let eps = Segmenter.segment(evs, now: now)
    #expect(eps.count == 3)                                   // PR → terminal → Slack, split on sustained topic change
    #expect(eps.map { $0.focusCount } == [2, 1, 3])
    #expect(eps[2].title.contains("general"))
    #expect(eps[0].urls == ["https://github.com/acme/widget-service/pull/385"])
    #expect(Int(eps[1].duration / 60) == 25)                  // dwell counted until the next switch
}

@Test func segmenterBreaksOnLongGaps() {
    let now = Date()
    let evs = [ev(120, "Chrome", "Docs", nil, base: now), ev(118, "Chrome", "Docs", nil, base: now),
               ev(30, "Chrome", "Docs", nil, base: now), ev(28, "Chrome", "Docs", nil, base: now)]   // 88 min away
    let eps = Segmenter.segment(evs, now: now)
    #expect(eps.count == 2)
    #expect(eps[0].end < eps[1].start)
}

@Test func segmenterCleansBrowserTitles() {
    #expect(Segmenter.cleanTitle("general (Channel) - Acme - Slack - High memory usage - 808 MB - Google Chrome - Jo (Work)") == "general (Channel) - Acme - Slack")
}

// MARK: memory store + refiner

@Test func refinerBuildsEpisodesEntitiesAndMentionsIdempotently() throws {
    let s = try tempStore(); let now = Date()
    for e in [ev(30, "Chrome", "login-timeout by x · Pull Request #385 · acme/widget-service", "https://github.com/acme/widget-service/pull/385", base: now),
              ev(28, "Chrome", "login-timeout by x · Pull Request #385 · acme/widget-service", "https://github.com/acme/widget-service/pull/385", base: now),
              ev(25, "Ghostty", "term", nil, base: now)] { try s.insert(e) }
    try s.insertIfChanged(Snapshot(ts: now.addingTimeInterval(-27 * 60), app: "Chrome", bundleID: "com.chrome", windowTitle: "PR", url: "https://github.com/acme/widget-service/pull/385", text: "please also look at acme/widget-service#390", hash: "h"))
    let e1 = try Refiner.refreshEpisodes(store: s, now: now); let m1 = try Refiner.refreshEntities(store: s, now: now)
    #expect(e1 >= 1); #expect(m1 == 4)   // 2 focus + snapshot url + text ref
    let pr = try s.entity(key: "github:acme/widget-service#385")
    #expect(pr?.mentionCount == 3); #expect(pr?.name == "login-timeout")   // title-derived name beats the owner/repo#n fallback
    #expect(try s.entity(key: "github:acme/widget-service#390") != nil)
    // second run: nothing new, episode count stable
    #expect(try Refiner.refreshEntities(store: s, now: now) == 0)
    _ = try Refiner.refreshEpisodes(store: s, now: now)
    #expect(try s.memoryStats().episodes == e1)
}

@Test func textOnlyEntityNeedsTwoScreensToBeConfirmed() throws {
    let s = try tempStore(); let now = Date()
    // One LinkedIn post, re-snapshotted four times while reading: one screen → the ticket-looking key is not confirmed.
    for i in 0..<4 {
        try s.insertIfChanged(Snapshot(ts: now.addingTimeInterval(Double(-300 + i * 5)), app: "Chrome", bundleID: "com.google.Chrome", windowTitle: "Feed | LinkedIn",
                                       url: "https://www.linkedin.com/feed/", text: "post \(i): tracked in DATA-412, see the thread", hash: "h\(i)"))
    }
    _ = try Refiner.refreshEntities(store: s, now: now)
    let t = try s.entity(key: "jira:DATA-412")!
    #expect(t.mentionCount == 4); #expect(try s.distinctScreens(entityID: t.id!) == 1); #expect(try s.confirmed(t) == false)
    // Seen again on another screen (a Slack message 20 min later): confirmed.
    try s.insertIfChanged(Snapshot(ts: now.addingTimeInterval(1200), app: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowTitle: "data (Channel) - Acme - Slack",
                                   url: nil, text: "DATA-412 is merged", hash: "s1"))
    _ = try Refiner.refreshEntities(store: s, now: now.addingTimeInterval(1300))
    #expect(try s.distinctScreens(entityID: t.id!) == 2); #expect(try s.confirmed(t))
}
