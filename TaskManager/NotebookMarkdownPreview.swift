import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ImageIO

struct NotebookPendingAsset: Identifiable {
    let id = UUID()
    let name: String
    let mime: String
    let bytes: Data
    var reference: String { "notebook-draft://" + id.uuidString }
    var isImage: Bool { mime.hasPrefix("image/") }
    var markdown: String { (isImage ? "!" : "") + "[" + NotebookAssetPath.markdownLabel(name) + "](" + reference + ")" }
}

struct NotebookMarkdownPreview: View {
    let source: String
    let api: TaskManagerAPI
    let noteID: String?
    var pending: [NotebookPendingAsset] = []
    var assetRevision: NotebookRefreshStamp? = nil

    private enum Part: Identifiable {
        case text(Int, String), asset(Int, String, String, Bool)
        var id: Int { switch self { case .text(let id, _), .asset(let id, _, _, _): id } }
    }

    private var parts: [Part] {
        // Recognize local assets separately from prose. Keep fenced example
        // code and arbitrary remote image destinations inert.
        let pattern = #"(!?)\[((?:\\.|[^\]\\])*)\]\(([^\s)]+)\)"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return [.text(0, source)] }
        var result: [Part] = []
        var buffer = ""
        var fence: Character?
        func flush() {
            guard !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { buffer = ""; return }
            result.append(.text(result.count, buffer)); buffer = ""
        }
        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.first
                if fence == marker { fence = nil } else if fence == nil { fence = marker }
                buffer += line + "\n"; continue
            }
            if fence != nil || line.hasPrefix("    ") || line.contains("`") {
                buffer += line + "\n"; continue
            }
            let ns = line as NSString
            var offset = 0
            for match in rx.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let target = ns.substring(with: match.range(at: 3))
                let image = ns.substring(with: match.range(at: 1)) == "!"
                let staged = pending.contains { $0.reference == target }
                let local = noteID.map { NotebookAssetPath.segments(target, noteID: $0) != nil } ?? false
                guard staged || local || image else { continue }
                buffer += ns.substring(with: NSRange(location: offset, length: match.range.location - offset))
                flush()
                result.append(.asset(result.count, ns.substring(with: match.range(at: 2)), target, image))
                offset = NSMaxRange(match.range)
            }
            buffer += ns.substring(from: offset) + "\n"
        }
        flush()
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(parts) { part in
                switch part {
                case .text(_, let text):
                    ChatMarkdown(source: text)
                case .asset(_, let label, let reference, let isImage):
                    if let local = pending.first(where: { $0.reference == reference }) {
                        if isImage, let picture = UIImage(data: local.bytes) {
                            Image(uiImage: picture).resizable().scaledToFit()
                                .frame(maxHeight: 480).accessibilityLabel(label)
                        } else {
                            Label(label, systemImage: "paperclip").font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else if let noteID, NotebookAssetPath.segments(reference, noteID: noteID) != nil {
                        NotebookAttachmentView(api: api, noteID: noteID, target: reference, label: label,
                                               image: isImage, assetRevision: assetRevision)
                            // A remote Markdown edit can replace an asset
                            // at the same positional part ID. Its image/file
                            // state belongs to the scoped reference, not row position.
                            .id(reference)
                    } else if let url = URL(string: reference), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                        Link(destination: url) {
                            Label(label.isEmpty ? "Open linked image" : label, systemImage: "photo")
                        }.font(.subheadline)
                    } else {
                        Label(label.isEmpty ? "Image unavailable" : label, systemImage: "photo")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NotebookAttachmentView: View {
    let api: TaskManagerAPI
    let noteID: String
    let target: String
    let label: String
    let image: Bool
    let assetRevision: NotebookRefreshStamp?
    private struct LoadKey: Hashable { let target: String; let revision: NotebookRefreshStamp? }
    @State private var picture: UIImage?
    @State private var file: URL?
    @State private var loading = false
    @State private var fetchGeneration = UUID()
    @State private var error = false
    @State private var showFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 480).accessibilityLabel(label)
            } else {
                Button {
                    Task { await fetch(open: !image) }
                } label: {
                    Label(error ? "Retry: " + label : label, systemImage: image ? "photo" : "paperclip")
                        .font(.subheadline).lineLimit(2)
                }.disabled(loading)
                if loading { ProgressView().controlSize(.small) }
            }
        }
        .task(id: LoadKey(target: target, revision: assetRevision)) {
            // Existing image views keep their decoded picture on a metadata
            // event. Missing assets can recover when an upload arrives.
            if image && picture == nil { await fetch(open: false, replacing: true) }
        }
        .sheet(isPresented: $showFile, onDismiss: { cleanup() }) {
            if let file {
                NavigationStack {
                    WorkspaceQuickLook(url: file)
                        .navigationTitle(label).navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Done") { showFile = false } }
                            ToolbarItem(placement: .primaryAction) { ShareLink(item: file) }
                        }
                }
            }
        }
        .onDisappear { if !showFile { cleanup() } }
    }

    @MainActor private func fetch(open: Bool, replacing: Bool = false) async {
        guard !loading || replacing else { return }
        if file != nil, open { showFile = true; return }
        let generation = UUID()
        fetchGeneration = generation
        loading = true; error = false
        defer { if fetchGeneration == generation { loading = false } }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("notebook-" + UUID().uuidString, isDirectory: true)
        let filename = NotebookAssetPath.segments(target, noteID: noteID)?.last ?? "Attachment"
        let destination = directory.appendingPathComponent(filename)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try await api.downloadNotebookAsset(target, noteID: noteID, to: destination)
            try Task.checkCancellation()
            guard fetchGeneration == generation else { throw CancellationError() }
            let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= ChatAttachment.maxBytes else { throw TaskManagerAPI.Failure.downloadTooLarge }
            if image {
                // Bound decoded pixels, not just compressed bytes.
                if let source = CGImageSourceCreateWithURL(destination as CFURL, nil),
                   let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                       kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 1600
                   ] as CFDictionary) {
                    picture = UIImage(cgImage: thumbnail)
                } else { error = true }
                try? FileManager.default.removeItem(at: directory)
            } else {
                file = destination; showFile = open
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            if !Task.isCancelled, fetchGeneration == generation { self.error = true }
        }
    }

    private func cleanup() {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()); self.file = nil }
    }
}
