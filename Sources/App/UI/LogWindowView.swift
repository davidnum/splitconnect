import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum LogFilter: String, CaseIterable, Identifiable {
    case all
    case infoAndErrors
    case errorsOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .infoAndErrors: String(localized: "Info and errors")
        case .errorsOnly: String(localized: "Errors only")
        }
    }

    func includes(_ level: LogLevel) -> Bool {
        switch self {
        case .all: true
        case .infoAndErrors: level <= .info
        case .errorsOnly: level == .error
        }
    }
}

struct LogWindowView: View {
    @Environment(LogStore.self) private var log
    @State private var selection = Set<LogEntry.ID>()
    @State private var searchText = ""
    @State private var filter = LogFilter.all
    @AppStorage("logAutoScroll") private var autoScroll = true
    @State private var confirmClear = false
    @State private var errorMessage: String?

    private var filteredEntries: [LogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return log.entries.filter { entry in
            filter.includes(entry.level) && (query.isEmpty || entry.message.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        let entries = filteredEntries
        ScrollViewReader { proxy in
            Table(entries, selection: $selection) {
                TableColumn("Time") { entry in
                    Text(Formatting.logTime.string(from: entry.date))
                        .foregroundStyle(color(for: entry.level))
                }
                .width(min: 90, ideal: 100, max: 140)
                TableColumn("Source") { entry in
                    Text(entry.source.title)
                        .foregroundStyle(entry.level == .error ? Color.red : Color.secondary)
                }
                .width(min: 70, ideal: 90, max: 140)
                TableColumn("Message") { entry in
                    Text(entry.message)
                        .foregroundStyle(color(for: entry.level))
                        .lineLimit(nil)
                        .help(entry.message)
                }
            }
            .font(.system(.callout, design: .monospaced))
            .onCopyCommand {
                [NSItemProvider(object: selectedText as NSString)]
            }
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? String(localized: "Log is empty") : String(localized: "No results"),
                        systemImage: searchText.isEmpty ? "doc.text" : "magnifyingglass"
                    )
                }
            }
            .onChange(of: log.entries.last?.id) {
                scrollToBottom(proxy, entries: filteredEntries)
            }
            .onChange(of: autoScroll) {
                scrollToBottom(proxy, entries: filteredEntries)
            }
            .onAppear {
                scrollToBottom(proxy, entries: entries)
            }
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search")
        .navigationTitle("Log")
        .navigationSubtitle("\(entries.count) of \(log.entries.count)")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Picker("Level", selection: $filter) {
                    ForEach(LogFilter.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .help("Message level")
                Toggle(isOn: $autoScroll) {
                    Label("Auto-scroll", systemImage: "arrow.down.to.line")
                }
                .help("Auto-scroll")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Formatting.copyToPasteboard(selectedText)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .help(selection.isEmpty ? String(localized: "Copy entire log") : String(localized: "Copy selection"))
                Button {
                    exportLog()
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .help("Save log to file")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([log.logDirectory])
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show log folder in Finder")
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .help("Clear Log")
                .disabled(log.entries.isEmpty)
            }
        }
        .confirmationDialog("Clear Log?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                selection.removeAll()
                log.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Entries will be removed from the window. Log files on disk are kept.")
        }
        .alert("Couldn’t Save Log", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .frame(minWidth: 600, minHeight: 300)
    }

    private var selectedText: String {
        log.text(for: selection.isEmpty ? nil : selection)
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .error: .red
        case .info: .primary
        case .debug, .trace: .secondary
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, entries: [LogEntry]) {
        guard autoScroll, let last = entries.last else { return }
        proxy.scrollTo(last.id, anchor: .bottom)
    }

    private func exportLog() {
        let panel = NSSavePanel()
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.dash))
        panel.nameFieldStringValue = "SplitConnect-\(stamp).log"
        panel.allowedContentTypes = [UTType(filenameExtension: "log") ?? .plainText, .plainText]
        panel.canCreateDirectories = true
        let text = log.text()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
