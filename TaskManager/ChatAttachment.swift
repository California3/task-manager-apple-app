import Foundation

enum ChatAttachment {
    static let maxBytes = 50 * 1024 * 1024

    enum Failure: LocalizedError {
        case size, invalidReference
        var errorDescription: String? {
            switch self {
            case .size: return "Choose a nonempty file of up to 50 MB."
            case .invalidReference: return "The server did not return a valid attachment reference."
            }
        }
    }

    static func reference(_ path: String) throws -> String {
        let prefix = "./uploads/"
        guard path.hasPrefix(prefix) else { throw Failure.invalidReference }
        let name = path.dropFirst(prefix.count)
        guard !name.isEmpty, name != ".", name != "..", name.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0))
        }) else { throw Failure.invalidReference }
        return "`" + path + "`"
    }

    static func insert(_ reference: String, in draft: String, selection: NSRange) -> (String, NSRange) {
        let range = Range(selection, in: draft) ?? draft.endIndex..<draft.endIndex
        let space = range.lowerBound != draft.startIndex && !draft[draft.index(before: range.lowerBound)].isWhitespace
        let fragment = (space ? " " : "") + reference + " "
        let location = NSRange(range, in: draft).location + fragment.utf16.count
        return (draft.replacingCharacters(in: range, with: fragment), NSRange(location: location, length: 0))
    }
}
