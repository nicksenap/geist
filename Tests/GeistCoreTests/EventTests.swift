import Foundation
import Testing
import os

@testable import GeistCore

@Test func busPersistsAndDeliversToSubscribers() throws {
    let s = try tempStore()
    let bus = EventBus(store: s)
    let received = OSAllocatedUnfairLock(initialState: [Event]())
    let focused = OSAllocatedUnfairLock(initialState: 0)
    bus.subscribe { event in received.withLock { $0.append(event) } }
    bus.subscribe(.focus) { _ in focused.withLock { $0 += 1 } }
    bus.emit(Event(.focus, ["app": "Chrome", "title": "Docs"]))
    bus.emit(Event(.idle, ["seconds": "300"]))
    let got = received.withLock { $0 }
    #expect(got.count == 2)
    #expect(focused.withLock { $0 } == 1)
    #expect(got[0].id != nil)
    let stored = try s.events()
    #expect(stored.count == 2)
    #expect(stored[0].data["app"] == "Chrome")
    #expect(stored[1].kind == .idle)
}

@Test func eventsFollowByIdAndFilterByKind() throws {
    let s = try tempStore()
    let a = try s.insert(Event(.focus))
    _ = try s.insert(Event(.snapshot))
    _ = try s.insert(Event(.idle))
    #expect(try s.events(afterID: a).count == 2)
    #expect(try s.events(kinds: [.idle]).count == 1)
    #expect(try s.lastEventID() == a + 2)
}

@Test func eventJSONLineIsFlat() throws {
    var e = Event(.focus, ["app": "Notes", "ref": "7"], ts: Date(timeIntervalSince1970: 0))
    e.id = 3
    let j = try JSONSerialization.jsonObject(with: Data(e.jsonLine.utf8)) as? [String: Any]
    #expect(j?["kind"] as? String == "focus")
    #expect(j?["app"] as? String == "Notes")
    #expect(j?["id"] as? Int == 3)
    #expect((j?["ts"] as? String)?.hasPrefix("1970-01-01") == true)
}
