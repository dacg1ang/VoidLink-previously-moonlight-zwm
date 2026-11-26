import Foundation

@main
enum RemoteTextPayloadTests {
    static func main() throws {
        let marked = try RemoteTextPayload.encode("你好 ni", hasMarkedText: true)
        precondition(marked == nil)

        try expectText("你好，世界。Hello！", encodedAs: "你好，世界。Hello！")
        try expectText(" 𠮷 👩🏽‍💻 🇭🇰 e\u{301} ", encodedAs: " 𠮷 👩🏽‍💻 🇭🇰 e\u{301} ")
        try expectText("一\r\n\n二\r三\n", encodedAs: "一\r\r二\r三\r")
        let limit = RemoteTextPayload.maximumBytes
        precondition(limit == 4_096)
        for unit in ["a", "é", "字", "🙂"] {
            let unitBytes = unit.utf8.count
            let almostFull = String(repeating: unit, count: (limit - 1) / unitBytes)
            let belowLimit = almostFull + String(repeating: "a", count: limit - 1 - almostFull.utf8.count)
            let atLimit = belowLimit + "!"
            try expectText(belowLimit, encodedAs: belowLimit)
            try expectText(atLimit, encodedAs: atLimit)
            try expectError(.tooLong, draft: atLimit + "!")
        }
        let emoji = String(repeating: "🙂", count: limit / 4)
        try expectText(emoji, encodedAs: emoji)
        try expectError(.tooLong, draft: emoji + "👩🏽‍💻")
        let breaks = String(repeating: "\r\n", count: limit)
        try expectText(breaks, encodedAs: String(repeating: "\r", count: limit))
        try expectError(.tooLong, draft: breaks + "\n")
        try expectError(.containsNull, draft: "一\u{0000}二")
        try expectError(.empty, draft: "")
        print("Remote text payload checks passed")
    }

    private static func expectText(_ draft: String, encodedAs expected: String) throws {
        let actual = try RemoteTextPayload.encode(draft, hasMarkedText: false)
        precondition(actual == Array(expected.utf8))
    }

    private static func expectError(_ expected: RemoteTextPayload.ValidationError, draft: String) throws {
        do {
            _ = try RemoteTextPayload.encode(draft, hasMarkedText: false)
            preconditionFailure("Expected \(expected)")
        } catch let error as RemoteTextPayload.ValidationError {
            precondition(error == expected)
        }
    }
}
