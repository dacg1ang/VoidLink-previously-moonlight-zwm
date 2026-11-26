import Foundation

enum RemoteTextPayload {
    // Client-side budget. Moonlight accepts a variable-length buffer and emits
    // each UTF-8 scalar on the wire. A single enqueue avoids partial text retries.
    static let maximumBytes = 4_096

    enum ValidationError: Error, Equatable {
        case empty
        case containsNull
        case tooLong
    }

    static func encode(_ draft: String, hasMarkedText: Bool) throws -> [UInt8]? {
        guard !hasMarkedText else { return nil }
        guard !draft.isEmpty else { throw ValidationError.empty }
        guard !draft.utf8.contains(0) else { throw ValidationError.containsNull }
        // Windows edit controls use CR for the character-input line break.
        // CRLF, lone CR and LF each represent one break in the draft.
        let normalized = draft.replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        guard normalized.utf8.count <= maximumBytes else { throw ValidationError.tooLong }
        return Array(normalized.utf8)
    }
}
