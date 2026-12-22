import Foundation
import SwiftUI

/// Bundled notice text is read locally only when the user opens this page.
struct ThirdPartyLicensesView: View {
    private struct Notice: Identifiable {
        let id: Int
        let title: String
        let text: String
    }
    @State private var notices: [Notice] = []
    @State private var loading = true

    var body: some View {
        List {
            ForEach(notices) { notice in
                NavigationLink {
                    ScrollView {
                        Text(verbatim: notice.text)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: 680, alignment: .leading)
                            .padding(20)
                            .frame(maxWidth: .infinity)
                    }
                    .navigationTitle(notice.title)
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label(notice.title, systemImage: "doc.text")
                        .font(.subheadline)
                }
            }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            else if notices.isEmpty { ContentUnavailableView("Licenses unavailable", systemImage: "doc.text") }
        }
        .navigationTitle("Open-source licenses")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            defer { loading = false }
            guard notices.isEmpty,
                  let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"),
                  let contents = try? String(contentsOf: url, encoding: .utf8) else { return }
            var name = "Acknowledgements"
            var lines: [String] = []
            var result: [Notice] = []
            for line in contents.components(separatedBy: .newlines) {
                if line.hasPrefix("========== "), line.hasSuffix(" ==========") {
                    if !lines.isEmpty {
                        result.append(.init(id: result.count, title: name, text: lines.joined(separator: "\n")))
                    }
                    name = String(line.dropFirst(11).dropLast(11))
                    lines = []
                } else { lines.append(line) }
            }
            if !lines.isEmpty { result.append(.init(id: result.count, title: name, text: lines.joined(separator: "\n"))) }
            notices = result
        }
    }
}
