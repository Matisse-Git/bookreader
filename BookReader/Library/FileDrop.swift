import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A file dragged in from another app (Files in Split View on the Duo's inner screen, or on iPad).
/// The system hands over a temporary copy that goes away once the drop ends, so it is copied to a
/// folder of our own first; the importer then copies it into the library like a picked file.
struct DroppedFile: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .item) { received in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("Dropped", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = folder.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: target)
            return DroppedFile(url: target)
        }
    }
}

extension View {
    /// Files dropped here are imported into this device's library.
    func importsDroppedFiles(_ importer: ImportManager, isEnabled: Bool = true) -> some View {
        dropDestination(for: DroppedFile.self, isEnabled: isEnabled) { files, _ in
            guard !files.isEmpty else { return }
            let urls = files.map(\.url)
            // Each drop sits in its own tmp/Dropped/<UUID> folder; once it is in the library that copy is not needed.
            importer.importPicked(urls) {
                for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            }
        }
    }
}

/// "Drop files here": the dashed target on the first-run screen when the inner screen is open.
struct FileDropZone: View {
    @Environment(ImportManager.self) private var importer
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Theme.accent)
            Text("Drop files here")
                .font(.subheadline.weight(.semibold))
            Text("Drag from Files in Split View")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 168)
        .background(zoneFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(zoneBorder)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .importsDroppedFiles(importer)
        .onDropSessionUpdated { session in
            switch session.phase {
            case .entering, .active: isTargeted = true
            default: isTargeted = false
            }
        }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
        .accessibilityElement(children: .combine)
    }

    private var zoneFill: Color {
        Theme.accent.opacity(isTargeted ? 0.12 : 0.04)
    }

    private var zoneBorder: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(Theme.accent.opacity(isTargeted ? 0.9 : 0.45), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
    }
}
