import SwiftUI
import SlimCore
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: QueueModel
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 14) {
            dropZone
            HStack(spacing: 10) {
                Text("Strength:")
                Picker("Strength", selection: $model.level) {
                    ForEach(Level.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 380)
                Spacer()
            }
            // Only the level whose loss can be seen says so.
            if let caution = model.level.caution {
                Text(caution)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.rows) { row in
                        RowView(row: row, isSelected: model.selected == row.id)
                            .onTapGesture { model.selected = model.selected == row.id ? nil : row.id }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Button("Show in Finder") { model.reveal() }
                    .disabled(model.revealTarget == nil)
                Spacer()
                Button("Stop") { model.stop() }
                    .disabled(!model.isWorking)
            }
        }
        .padding(18)
        .frame(minWidth: 500, minHeight: 400)
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            Self.urls(from: providers) { model.add($0) }
            return true
        }
    }

    private var dropZone: some View {
        Text("Drop PDF, Keynote or PowerPoint files here")
            .font(.title3)
            .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 92)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                    .background(RoundedRectangle(cornerRadius: 12).fill(isTargeted ? Color.accentColor.opacity(0.08) : Color.clear))
            )
            .contentShape(Rectangle())
            .onTapGesture { chooseFiles() }
            .help("Drop files here, or click to choose them")
    }

    /// Clicking the drop zone opens the usual file picker.
    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.pdf] + ["key", "pptx"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { model.add(panel.urls) }
    }

    /// Turns what was dropped into file addresses, in the order it was dropped.
    static func urls(from providers: [NSItemProvider], then deliver: @escaping @MainActor ([URL]) -> Void) {
        var found = [URL?](repeating: nil, count: providers.count)
        let lock = NSLock(), group = DispatchGroup()
        for (i, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock(); found[i] = url; lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { MainActor.assumeIsolated { deliver(found.compactMap { $0 }) } }
    }
}
