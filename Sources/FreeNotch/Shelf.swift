import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Keeps references to dropped files (they are not copied). Persists across launches.
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [URL] = []
    private let key = "shelfPaths"

    init() {
        let paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        items = paths.map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func add(_ url: URL) {
        guard !items.contains(url) else { return }
        withAnimation(.spring(response: 0.3)) { items.append(url) }
        save()
    }

    func remove(_ url: URL) {
        withAnimation(.spring(response: 0.3)) { items.removeAll { $0 == url } }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    private func save() {
        UserDefaults.standard.set(items.map(\.path), forKey: key)
    }
}

struct ShelfView: View {
    @EnvironmentObject var shelf: ShelfStore
    @State private var targeted = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(targeted ? 0.12 : 0.05))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(Color.white.opacity(targeted ? 0.8 : 0.22))

            if shelf.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 22))
                    Text("Trascina qui i file")
                        .font(.system(size: 11))
                }
                .foregroundStyle(Color.white.opacity(0.55))
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(shelf.items, id: \.self) { url in
                            ShelfItemView(url: url)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            let store = shelf
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { store.add(url) } }
                }
            }
            return true
        }
        .contextMenu {
            if !shelf.items.isEmpty {
                Button("Svuota la mensola") { shelf.clear() }
            }
        }
    }
}

struct ShelfItemView: View {
    let url: URL
    @EnvironmentObject var shelf: ShelfStore

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 46, height: 46)
            Text(url.lastPathComponent)
                .font(.system(size: 10))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 66)
                .foregroundStyle(Color.white.opacity(0.85))
        }
        .overlay(alignment: .topTrailing) {
            Button { shelf.remove(url) } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.white.opacity(0.7), Color.black.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("Togli dalla mensola")
        }
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .contextMenu {
            Button("Apri") { NSWorkspace.shared.open(url) }
            Button("Mostra nel Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Togli dalla mensola") { shelf.remove(url) }
        }
        .help(url.path)
    }
}
