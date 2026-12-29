import Foundation

extension NSRegularExpression {
    static func compiled(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            fatalError("invalid pattern \(pattern): \(error)")
        }
    }
}

extension String {
    public init(utf8 data: Data) {
        self = String(bytes: data, encoding: .utf8) ?? ""
    }
}
