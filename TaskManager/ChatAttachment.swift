import Foundation

struct DraftChatAttachment: Identifiable {
    let id = UUID()
    let filename: String
    let reference: String
    let thumbnail: Data?
}

struct ChatWorkspaceFilePage: Decodable {
    let files: [ChatWorkspaceFile]
    let truncated: Bool
}

struct ChatWorkspaceFile: Decodable, Identifiable {
    let path: String
    let name: String
    let size: Int64?
    var id: String { path }
}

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

    static func workspaceReference(_ path: String) throws -> String {
        guard path.hasPrefix("./"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !path.contains("\\") else { throw Failure.invalidReference }
        let segments = path.dropFirst(2).split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw Failure.invalidReference
        }
        // Preserve spaces and Unicode verbatim, including filenames with
        // backticks, without interpreting the path as Markdown.
        let longest = path.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: longest + 1)
        return longest == 0 && path.last?.isWhitespace != true ? fence + path + fence
            : fence + " " + path + " " + fence
    }

    static func insert(_ reference: String, in draft: String, selection: NSRange) -> (String, NSRange) {
        let range = Range(selection, in: draft) ?? draft.endIndex..<draft.endIndex
        let space = range.lowerBound != draft.startIndex && !draft[draft.index(before: range.lowerBound)].isWhitespace
        let fragment = (space ? " " : "") + reference + " "
        let location = NSRange(range, in: draft).location + fragment.utf16.count
        return (draft.replacingCharacters(in: range, with: fragment), NSRange(location: location, length: 0))
    }
}


enum ChatPhoto: Equatable {
    case inline(String)
    case workspace(String)
    case external(URL)

    static let maxInlineCharacters = 12 * 1024 * 1024
    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "tiff", "bmp"]
    private static let mediaTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp", "image/heic",
                                                   "image/heif", "image/avif", "image/tiff", "image/bmp"]

    static func uploadedPhoto(_ path: String) -> Self? {
        guard (try? ChatAttachment.reference(path)) != nil,
              imageExtensions.contains((path as NSString).pathExtension.lowercased()) else { return nil }
        return .workspace(path)
    }

    static func attachments(in source: String) -> (photos: [ChatPhoto], text: String) {
        guard source.contains("./uploads/") else { return ([], source) }
        var photos: [ChatPhoto] = []
        var prose: [String] = []
        var codeFence: Character?
        for line in source.components(separatedBy: "\n") {
            let item = line.trimmingCharacters(in: .whitespaces)
            if let marker = item.first, marker == "`" || marker == "~", item.hasPrefix(String(repeating: marker, count: 3)) {
                if codeFence == marker { codeFence = nil }
                else if codeFence == nil { codeFence = marker }
                prose.append(line)
                continue
            }
            var pic: ChatPhoto?
            if codeFence == nil && photos.count < 8 {
                if item.hasPrefix("`"), item.hasSuffix("`"), item.count > 2 {
                    pic = uploadedPhoto(String(item.dropFirst().dropLast()))
                } else if item.hasPrefix("!["), item.hasSuffix(")"), let start = item.range(of: "](") {
                    pic = uploadedPhoto(String(item[start.upperBound..<item.index(before: item.endIndex)]))
                }
            }
            if let pic {
                if !photos.contains(pic) { photos.append(pic) }
            } else {
                prose.append(line)
            }
        }
        return (photos, prose.joined(separator: "\n"))
    }

    struct Source: Decodable {
        let photo: ChatPhoto?

        enum Keys: String, CodingKey {
            case type, data, url, mediaType
            case wireMedia = "media_type"
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let type = try? fields.decode(String.self, forKey: .type)
            if type == "base64" {
                let mime = (try? fields.decode(String.self, forKey: .mediaType))
                    ?? (try? fields.decode(String.self, forKey: .wireMedia)) ?? "image/png"
                let data = try? fields.decode(String.self, forKey: .data)
                if let data, Self.isAllowed(mime, data) { photo = .inline(data) }
                else { photo = nil }
            } else if type == "url", let raw = try? fields.decode(String.self, forKey: .url) {
                if let local = ChatPhoto.uploadedPhoto(raw) {
                    photo = local
                } else if raw.hasPrefix("data:"), let marker = raw.range(of: ";base64,") {
                    let mime = String(raw[raw.index(raw.startIndex, offsetBy: 5)..<marker.lowerBound])
                    let data = String(raw[marker.upperBound...])
                    photo = Self.isAllowed(mime, data) ? .inline(data) : nil
                } else if let url = URL(string: raw), url.scheme == "https", url.host != nil,
                          url.user == nil, url.password == nil {
                    photo = .external(url)
                } else {
                    photo = nil
                }
            } else {
                photo = nil
            }
        }

        private static func isAllowed(_ mime: String, _ data: String) -> Bool {
            ChatPhoto.mediaTypes.contains(mime.lowercased()) && !data.isEmpty &&
                data.utf8.count <= ChatPhoto.maxInlineCharacters
        }
    }
}
