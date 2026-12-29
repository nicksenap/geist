import Foundation
import SQLite3

struct Sighting {
    let entity: Entity
    let kind: Kind
    let ref: Int64
    let ts: Date
    let context: String?

    static func all(in event: FocusEvent, using classifier: Classifier) -> [Sighting] {
        guard event.windowTitle != "[redacted]", let ref = event.id, let url = event.url else { return [] }
        return page(url, event.windowTitle, .focus, ref, event.ts, classifier)
    }

    static func all(in visit: Visit, using classifier: Classifier) -> [Sighting] {
        guard let ref = visit.id else { return [] }
        return page(visit.url, visit.title, .visit, ref, visit.ts, classifier)
    }

    static func all(in snapshot: Snapshot, using classifier: Classifier) -> [Sighting] {
        guard snapshot.windowTitle != "[redacted]", let ref = snapshot.id else { return [] }
        let shown = snapshot.url.map { page($0, snapshot.windowTitle, .snapshot, ref, snapshot.ts, classifier) } ?? []
        let found = Extractor.entities(inText: snapshot.text, bundleID: snapshot.bundleID, using: classifier)
        return shown + found.map { Sighting(entity: $0.entity, kind: .snapshot, ref: ref, ts: snapshot.ts, context: $0.context) }
    }

    private static func page(
        _ url: String, _ title: String, _ kind: Kind, _ ref: Int64, _ ts: Date, _ classifier: Classifier
    ) -> [Sighting] {
        guard let entity = Extractor.primaryEntity(url: url, title: title, using: classifier) else { return [] }
        return [Sighting(entity: entity, kind: kind, ref: ref, ts: ts, context: Segmenter.cleanTitle(title))]
    }
}

extension Store {
    func record(_ sighting: Sighting) throws -> Bool {
        var entity = sighting.entity
        entity.firstSeen = sighting.ts
        entity.lastSeen = sighting.ts
        return try transaction {
            let id = try upsert(entity)
            return try mention(
                Mention(entityID: id, kind: sighting.kind, refID: sighting.ref, ts: sighting.ts, context: sighting.context))
        }
    }

    func replaceMentions(_ kind: Kind, from first: Int64, through last: Int64, with sightings: [Sighting]) throws {
        try transaction {
            try run("DELETE FROM mentions WHERE kind=? AND ref_id>=? AND ref_id<=?", [kind.rawValue, first, last])
            for sighting in sightings { _ = try record(sighting) }
        }
    }

    func rereadSessions() throws {
        try sync { try run("UPDATE sessions SET mtime=0", []) }
    }

    func forgetEntities(where isForgotten: (String) -> Bool) throws {
        try transaction {
            let known = try rows("SELECT id,key FROM entities", []) { (sqlite3_column_int64($0, 0), text($0, 1)) }
            for (id, key) in known where isForgotten(key) { try deleteEntity(id: id) }
        }
    }
}
