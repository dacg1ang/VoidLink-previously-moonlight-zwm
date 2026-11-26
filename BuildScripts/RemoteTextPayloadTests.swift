import Foundation

@main
enum RemoteTextPayloadTests {
    static func main() throws {
        let marked = try RemoteTextPayload.encode("你好 ni", hasMarkedText: true)
        precondition(marked == nil)

        try expectText("你好，世界。Hello！", encodedAs: "你好，世界。Hello！")
        try expectText(" 𠮷 👩🏽‍💻 🇭🇰 e\u{301} ", encodedAs: " 𠮷 👩🏽‍💻 🇭🇰 e\u{301} ")
        try expectText("一\r\n\n二\r三\n", encodedAs: "一\r\r二\r三\r")
        let boundary = String(repeating: "🙂", count: RemoteTextPayload.maximumBytes / 4)
        try expectText(boundary, encodedAs: boundary)
        try expectError(.tooLong, draft: boundary + "啊")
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
