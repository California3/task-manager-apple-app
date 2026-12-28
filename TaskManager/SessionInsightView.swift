import SwiftUI
import UIKit

struct SessionInsightView: View {
    let api: TaskManagerAPI
    let sessionID: String
    let page: SessionPage
    let openMemory: (SessionMemoryIndex.File) -> Void
    let jump: (Date) -> Void
    @State private var memory: SessionMemoryIndex?
    @State private var timeline: SessionTimelineDocument?
    @State private var entries: [SessionTimelineEntry] = []
    @State private var days: [SessionReportDate] = []
    @State private var selectedDay: String?
    @State private var showsReportCalendar = true
    @State private var report: SessionReportDocument?
    @State private var loading = true
    @State private var detailLoading = false
    @State private var error: String?
    @State private var detailError: String?

    var body: some View {
        Group {
            if loading { ProgressView("Loading \(page.title)…").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let error { failure(error, retry: reload) }
            else {
                switch page {
                case .chat, .files: EmptyView()
                case .memory: memoryPane
                case .timeline: timelinePane
                case .report: reportPane
                }
            }
        }
        .task(id: page) { await reload() }
        .task(id: selectedDay) { await loadReportDocument() }
    }

    @ViewBuilder private var memoryPane: some View {
        if let memory, !memory.files.isEmpty {
            List {
                if memory.shared == true {
                    Section { Label("These notes are shared by sessions in this project.", systemImage: "person.2")
                        .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let index = memory.files.first(where: { $0.filename == "MEMORY.md" }) {
                    Section("Index") { memoryRow(index) }
                }
                Section("Referenced notes") {
                    let files = memory.files.filter { $0.filename != "MEMORY.md" && $0.referenced == true }
                    if files.isEmpty { Text("No notes are linked from the index.").foregroundStyle(.secondary) }
                    ForEach(files) { memoryRow($0) }
                }
                let unindexed = memory.files.filter { $0.filename != "MEMORY.md" && $0.referenced != true }
                if !unindexed.isEmpty { Section("Unindexed notes") { ForEach(unindexed) { memoryRow($0) } } }
            }
            .widePageRail(.reading, paneOwnsBackground: true)
            .refreshable { await reload() }
        } else { empty("No memory notes", "brain") }
    }

    private func memoryRow(_ file: SessionMemoryIndex.File) -> some View {
        Button {
            openMemory(file)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.text").foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: file.filename == "MEMORY.md" ? "Memory index" : file.label)
                        .font(.subheadline.weight(.semibold))
                    if file.filename != "MEMORY.md", let note = file.note, !note.isEmpty {
                        // A list subtitle is metadata rather than a full Markdown
                        // article: keep it at the same leading edge as the title.
                        // Inline emphasis remains available in a compact Text.
                        let summary = (try? AttributedString(markdown: note,
                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                            ?? AttributedString(note)
                        Text(summary)
                            .font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if file.wikiSource?.stale == true {
                        Text("Wiki source has changed")
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("session-memory-file-" + file.id)
    }

    @ViewBuilder private var timelinePane: some View {
        if entries.isEmpty, let source = timeline?.markdown, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            article(source, placeholder: "No timeline entries", refresh: reload)
        } else if entries.isEmpty {
            empty(timeline?.rebuild?.phase == "running" ? "Timeline is being updated" : "No timeline entries", "clock")
        } else {
            List {
                if timeline?.rebuild?.phase == "running" {
                    Label("The server is updating this timeline.", systemImage: "clock").foregroundStyle(.secondary)
                }
                ForEach(Array(Set(entries.map(\.dateKey))).sorted(by: >), id: \.self) { day in
                    Section(day.isEmpty ? "Undated" : day) {
                        ForEach(entries.filter { $0.dateKey == day }) { entry in
                            timelineRow(entry)
                        }
                    }
                }
            }
            .widePageRail(.reading, paneOwnsBackground: true)
            .refreshable { await reload() }
        }
    }

    private func timelineRow(_ entry: SessionTimelineEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    if let time = entry.timeLabel {
                        Text(verbatim: time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Text(verbatim: entry.title).font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let date = entry.jumpDate() {
                    Button {
                        jump(date)
                    } label: {
                        Image(systemName: "arrow.turn.up.left")
                            .font(.subheadline.weight(.medium))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Jump to chat")
                    .accessibilityHint("Opens the conversation at this entry")
                    .accessibilityIdentifier("timeline-jump-" + String(entry.id))
                }
            }
            if !entry.markdown.isEmpty { ChatMarkdown(source: entry.markdown).equatable() }
        }
        .padding(.vertical, 5)
    }

    @ViewBuilder private var reportPane: some View {
        if days.isEmpty { empty("No report dates", "chart.bar.doc.horizontal") }
        else {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        withAnimation(.easeInOut(duration: 0.20)) { showsReportCalendar.toggle() }
                    } label: {
                        Label(selectedReportDate, systemImage: "calendar")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Report date")
                    .accessibilityValue(selectedDay ?? "")
                    .accessibilityHint(showsReportCalendar ? "Hides calendar" : "Shows calendar")
                    .accessibilityIdentifier("session-report-date")
                    .disabled(selectedDay == nil)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                if showsReportCalendar {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            SessionReportCalendar(days: days, selectedDay: selectedDay) { date in
                                selectDay(date)
                                withAnimation(.easeInOut(duration: 0.20)) { showsReportCalendar = false }
                            }
                            .frame(minHeight: 320)
                            Label("Dates with a report", systemImage: "circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                        }
                        .frame(maxWidth: 440)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity)
                    }
                }
                Divider()
                // Choose a day without squeezing the report into a short
                // strip on the outer screen. Closing the calendar restores it.
                if !showsReportCalendar {
                    if detailLoading { ProgressView("Loading report…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else if let detailError { failure(detailError, retry: loadReportDocument) }
                    else if let report, report.exists {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Label(report.isToday == true ? "Today" : "Archived report", systemImage: "doc.text")
                                    if let count = report.entryCount {
                                        Text("\(count) timeline entries")
                                    }
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                ChatMarkdown(source: report.markdown).equatable()
                            }
                            .frame(maxWidth: 680, alignment: .leading)
                            .padding()
                            .frame(maxWidth: .infinity)
                        }
                        .refreshable { await reload(); await loadReportDocument() }
                    } else { empty("No report generated for this date", "doc.badge.clock") }
                }
            }
        }
    }

    private var selectedReportDate: String {
        guard let selectedDay, let date = SessionReportCalendar.date(for: selectedDay) else { return "Choose date" }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private func article(_ source: String, placeholder: String, refresh: @escaping @MainActor () async -> Void) -> some View {
        ScrollView {
            Group {
                if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { Text(placeholder).foregroundStyle(.secondary) }
                else { ChatMarkdown(source: source).equatable() }
            }
            .frame(maxWidth: 680, alignment: .leading).padding().frame(maxWidth: .infinity)
        }
        .refreshable { await refresh() }
    }

    private func empty(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            ContentUnavailableView(title, systemImage: icon)
            Button("Refresh") { Task { await reload() } }.buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failure(_ message: String, retry: @escaping @MainActor () async -> Void) -> some View {
        ContentUnavailableView {
            Label("Couldn’t load \(page.title)", systemImage: "exclamationmark.circle")
        } description: {
            Text(verbatim: message)
        } actions: {
            Button("Retry") { Task { await retry() } }.buttonStyle(.bordered)
        }
    }

    @MainActor private func reload() async {
        error = nil
        defer { loading = false }
        do {
            switch page {
            case .chat, .files: break
            case .memory:
                let result = try await api.sessionMemory(sessionID)
                try Task.checkCancellation()
                memory = result
            case .timeline:
                let result = try await api.sessionTimeline(sessionID)
                try Task.checkCancellation()
                timeline = result
                entries = SessionTimelineEntry.parse(result.markdown)
            case .report:
                let list = try await api.sessionReportDates(sessionID)
                try Task.checkCancellation()
                days = list
                if let selectedDay, !list.contains(where: { $0.date == selectedDay }) {
                    selectDay(nil)
                    showsReportCalendar = true
                }
            }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func selectDay(_ day: String?) {
        guard selectedDay != day else { return }
        selectedDay = day
        report = nil
        detailError = nil
        detailLoading = day != nil
    }

    @MainActor private func loadReportDocument() async {
        guard let selectedDay else { return }
        detailLoading = report == nil
        detailError = nil
        do {
            let value = try await api.sessionReport(sessionID, day: selectedDay)
            try Task.checkCancellation()
            guard self.selectedDay == selectedDay else { return }
            report = value
        } catch {
            guard !Task.isCancelled, self.selectedDay == selectedDay else { return }
            detailError = error.localizedDescription
        }
        detailLoading = false
    }
}



struct SessionMemoryRoute: Hashable, Identifiable {
    let filename: String
    let title: String
    var id: String { filename }

    init(_ file: SessionMemoryIndex.File) {
        filename = file.filename
        title = file.filename == "MEMORY.md" ? "Memory index" : file.label
    }
}

struct SessionMemoryPreviewScreen: View {
    let api: TaskManagerAPI
    let sessionID: String
    let route: SessionMemoryRoute
    @State private var document: SessionMemoryDocument?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var readerRevision = 0

    var body: some View {
        Group {
            if let document {
                if document.exists {
                    WikiDocumentReader(summary: nil, document: document.content, emptyMessage: "This note is empty.")
                        .id(readerRevision)
                        .refreshable { await load() }
                        .accessibilityIdentifier("session-memory-preview")
                } else {
                    ContentUnavailableView {
                        Label("Note unavailable", systemImage: "doc")
                    } actions: {
                        Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
                    }
                }
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t open note", systemImage: "doc.badge.exclamationmark")
                } description: {
                    Text(verbatim: failure)
                } actions: {
                    Button("Retry") { attempt += 1 }.buttonStyle(.bordered)
                }
            } else {
                ProgressView("Opening note…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if let document, document.exists, !document.content.isEmpty {
                ToolbarItem(placement: WorkspaceDesktopHost.isCatalyst ? .primaryAction : .secondaryAction) {
                    Button("Copy Markdown", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = document.content
                    }
                }
            }
        }
        .task(id: attempt) { await load() }
    }

    @MainActor private func load() async {
        failure = nil
        do {
            let result = try await api.sessionMemoryFile(sessionID, filename: route.filename)
            try Task.checkCancellation()
            if document?.content != result.content { readerRevision += 1 }
            document = result
        } catch {
            guard !Task.isCancelled else { return }
            document = nil
            failure = error.localizedDescription
        }
    }
}

private struct SessionReportCalendar: UIViewRepresentable {
    let days: [SessionReportDate]
    let selectedDay: String?
    let select: (String) -> Void

    fileprivate static var reportCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.timeZone = .current
        return calendar
    }

    static func date(for key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return reportCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    private static func key(for components: DateComponents) -> String? {
        guard let year = components.year, let month = components.month, let day = components.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.calendar = Self.reportCalendar
        view.locale = .current
        view.wantsDateDecorations = true
        view.delegate = context.coordinator
        view.selectionBehavior = UICalendarSelectionSingleDate(delegate: context.coordinator)
        view.accessibilityIdentifier = "session-report-calendar"
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        let controller = context.coordinator
        controller.select = select
        let allDays = Set(days.map(\.date))
        let reportDays = Set(days.filter(\.exists).map(\.date))
        let changedDays = controller.reportDays.symmetricDifference(reportDays)
        let calendar = Self.reportCalendar
        if controller.allDays != allDays {
            controller.allDays = allDays
            let dates = allDays.compactMap(Self.date(for:)).sorted()
            if let first = dates.first, let last = dates.last,
               let afterLast = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: last)) {
                view.availableDateRange = DateInterval(start: calendar.startOfDay(for: first), end: afterLast.addingTimeInterval(-1))
            }
        }
        controller.reportDays = reportDays
        if !changedDays.isEmpty {
            let components = changedDays.intersection(allDays).compactMap(Self.date(for:)).map {
                calendar.dateComponents([.year, .month, .day], from: $0)
            }
            view.reloadDecorations(forDateComponents: components, animated: false)
        }
        let visibleKey = selectedDay ?? reportDays.max() ?? allDays.max()
        if let visibleKey, let date = Self.date(for: visibleKey),
           controller.visibleDay != visibleKey || controller.selectedDay != selectedDay {
            controller.visibleDay = visibleKey
            controller.selectedDay = selectedDay
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            view.setVisibleDateComponents(components, animated: false)
            (view.selectionBehavior as? UICalendarSelectionSingleDate)?.setSelected(
                selectedDay == nil ? nil : components, animated: false)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UICalendarView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fitted = uiView.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        )
        return CGSize(width: width, height: max(320, fitted.height))
    }

    final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        var allDays: Set<String> = []
        var reportDays: Set<String> = []
        var selectedDay: String?
        var visibleDay: String?
        var select: ((String) -> Void)?

        func calendarView(_ calendarView: UICalendarView, decorationFor dateComponents: DateComponents) -> UICalendarView.Decoration? {
            guard let day = SessionReportCalendar.key(for: dateComponents), reportDays.contains(day) else { return nil }
            return .default(color: .systemBlue, size: .small)
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate, canSelectDate dateComponents: DateComponents?) -> Bool {
            guard let dateComponents, let day = SessionReportCalendar.key(for: dateComponents) else { return false }
            return allDays.contains(day)
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?) {
            guard let dateComponents, let day = SessionReportCalendar.key(for: dateComponents), allDays.contains(day) else { return }
            select?(day)
        }
    }
}


// Keep page identity and interactive transition completion under one native
// controller. None of the hosted lists/loads can change the pager selection.
struct SessionDetailsPager: UIViewControllerRepresentable {
    @Environment(\.isWideWorkspace) private var isWideWorkspace
    @Environment(\.workspacePanePalette) private var palette
    @Binding var selection: SessionPage
    let content: (SessionPage) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.view.backgroundColor = .clear
        controller.view.clipsToBounds = true
        controller.view.accessibilityIdentifier = "session-detail-pager"
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        context.coordinator.show(selection, in: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.updateInput(self)
        context.coordinator.request(selection, in: controller)
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var input: SessionDetailsPager
        private var pages: [SessionPage: UIHostingController<AnyView>] = [:]
        private var settled: SessionPage
        private var swiping = false
        private var queued: SessionPage?

        init(_ input: SessionDetailsPager) {
            self.input = input
            self.settled = input.selection
        }

        func updateInput(_ updated: SessionDetailsPager) {
            let appearanceChanged = input.isWideWorkspace != updated.isWideWorkspace
                || input.palette != updated.palette
            input = updated
            if appearanceChanged {
                for (page, host) in pages { host.rootView = pageContent(page) }
            }
        }

        private func pageContent(_ page: SessionPage) -> AnyView {
            AnyView(input.content(page)
                .environment(\.isWideWorkspace, input.isWideWorkspace)
                .environment(\.workspacePanePalette, input.palette))
        }

        private func host(for page: SessionPage) -> UIHostingController<AnyView> {
            if let host = pages[page] { return host }
            let host = UIHostingController(rootView: pageContent(page))
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            pages[page] = host
            return host
        }

        func show(_ page: SessionPage, in controller: UIPageViewController) {
            // A segmented-control tap commits directly; it must not compete
            // with an interactive UIKit page turn already in flight.
            settled = page
            controller.setViewControllers([host(for: page)], direction: .forward, animated: false)
        }

        func request(_ page: SessionPage, in controller: UIPageViewController) {
            if swiping {
                if page != settled || queued != nil { queued = page }
            } else if page != settled {
                show(page, in: controller)
            }
        }

        private func neighbor(of controller: UIViewController, offset: Int) -> UIViewController? {
            let order = SessionPage.allCases
            guard let current = pages.first(where: { $0.value === controller })?.key,
                  let index = order.firstIndex(of: current), order.indices.contains(index + offset) else { return nil }
            return host(for: order[index + offset])
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbor(of: viewController, offset: -1)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbor(of: viewController, offset: 1)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                willTransitionTo pendingViewControllers: [UIViewController]) {
            swiping = true
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            swiping = false
            if let queued {
                self.queued = nil
                show(queued, in: pageViewController)
            } else if completed, let active = pageViewController.viewControllers?.first,
                      let page = pages.first(where: { $0.value === active })?.key {
                settled = page
            }
            if input.selection != settled { input.selection = settled }
        }
    }
}
