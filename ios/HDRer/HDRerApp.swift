import SwiftUI
import UniformTypeIdentifiers
import Foundation
import UIKit

@main
struct HDRerApp: App {
    var body: some Scene { WindowGroup { StudioView() } }
}

final class CancelFlag {
    private let lock = NSLock()
    private var value = false
    func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

final class Studio: ObservableObject {
    let labels = ["Register exposures", "Camera response", "Merge HDR", "Write HDR master", "Generate preview"]
    @Published var project: URL?
    @Published var completed = 0
    @Published var busy = false
    @Published var status = "Import 2–16 compatible exposure-bracketed JPEG or PNG photos."
    @Published var fraction = 0.0
    @Published var srgb = false
    let cancelled = CancelFlag()
    struct SavedProject: Identifiable {
        let root: URL
        let stages: Int
        let bytes: Int64
        let modified: Date
        var id: String { root.path }
    }
    @Published var savedProjects: [SavedProject] = []
    @Published var freeBytes: Int64 = 0

    private var projectsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HDRer", isDirectory: true)
    }

    init() {
        if let name = UserDefaults.standard.string(forKey: "currentProject"),
           name.hasPrefix("project-"), !name.contains("/") {
            let root = projectsDirectory.appendingPathComponent(name)
            let n = HDRerBridge.completed(root: root.path)
            if n >= 0 { project = root; completed = n; status = "Saved project restored." }
        }
    }

    func refreshProjects() {
        let directory = projectsDirectory
        DispatchQueue.global(qos: .utility).async {
            let manager = FileManager.default
            let urls = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            let list: [SavedProject] = urls.compactMap { root in
                guard root.lastPathComponent.hasPrefix("project-"),
                      UUID(uuidString: String(root.lastPathComponent.dropFirst(8))) != nil,
                      let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
                      values.isDirectory == true else { return nil }
                let stages = HDRerBridge.completed(root: root.path)
                guard stages >= 0 else { return nil }
                var bytes: Int64 = 0
                if let iterator = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
                    for case let file as URL in iterator {
                        if let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true {
                            bytes += Int64(info.fileSize ?? 0)
                        }
                    }
                }
                return SavedProject(root: root, stages: stages, bytes: bytes, modified: values.contentModificationDate ?? .distantPast)
            }.sorted { $0.modified > $1.modified }
            let free = (try? directory.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity) ?? 0
            DispatchQueue.main.async {
                if !self.busy { self.savedProjects = list; self.freeBytes = Int64(free) }
            }
        }
    }

    func openProject(_ item: SavedProject) {
        guard !busy else { return }
        let n = HDRerBridge.completed(root: item.root.path)
        guard n >= 0 else { status = "Project unavailable."; refreshProjects(); return }
        project = item.root; completed = n
        UserDefaults.standard.set(item.root.lastPathComponent, forKey: "currentProject")
        status = "Saved project opened."
    }

    func clearGenerated() {
        guard !busy, let root = project else { return }
        busy = true; status = "Clearing generated files…"; fraction = 0
        DispatchQueue.global(qos: .userInitiated).async {
            let code = HDRerBridge.reset(root: root.path, stage: 0)
            DispatchQueue.main.async {
                self.busy = false
                if code == 0 { self.completed = 0; self.status = "Generated files cleared. Imported originals retained." }
                else { self.status = "Could not clear generated files." }
                self.refreshProjects()
            }
        }
    }

    func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func importPhotos(_ urls: [URL]) {
        guard !busy else { return }
        guard (2...16).contains(urls.count) else { status = "Select 2–16 photos."; return }
        busy = true; cancelled.set(false); fraction = 0; status = "Importing original files…"
        let root = projectsDirectory.appendingPathComponent("project-" + UUID().uuidString)
        let method = srgb ? 1 : 0
        DispatchQueue.global(qos: .userInitiated).async {
            var scoped: [URL] = []
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            do {
                try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
                for url in urls where url.startAccessingSecurityScopedResource() { scoped.append(url) }
                guard !self.cancelled.get() else {
                    DispatchQueue.main.async { self.busy = false; self.status = "Import cancelled." }; return
                }
                let code = HDRerBridge.create(root: root.path, paths: urls.map(\.path), method: method)
                DispatchQueue.main.async {
                    self.busy = false
                    if code == 0 {
                        self.project = root; self.completed = 0
                        UserDefaults.standard.set(root.lastPathComponent, forKey: "currentProject")
                        self.status = "Project saved. Run registration first."
                        self.refreshProjects()
                    } else {
                        self.status = "Import rejected (\(code)). Check JPEG/PNG, compatible EXIF exposure tags and orientation."
                    }
                }
            } catch {
                DispatchQueue.main.async { self.busy = false; self.status = error.localizedDescription }
            }
        }
    }

    func run(all: Bool, reset: Int? = nil) {
        guard !busy, let root = project else { return }
        let start = reset ?? completed
        guard start < labels.count else { return }
        busy = true; cancelled.set(false); fraction = 0; status = "Processing…"
        DispatchQueue.global(qos: .userInitiated).async {
            defer { DispatchQueue.main.async { self.busy = false; self.refreshProjects() } }
            if let reset {
                guard HDRerBridge.reset(root: root.path, stage: reset) == 0 else {
                    DispatchQueue.main.async { self.status = "Could not reset stage." }; return
                }
                DispatchQueue.main.async { self.completed = reset }
            }
            for stage in start..<(all ? self.labels.count : start + 1) {
                if self.cancelled.get() { break }
                DispatchQueue.main.async { self.status = self.labels[stage]; self.fraction = 0 }
                let code = HDRerBridge.run(root: root.path, stage: stage) { done, total in
                    DispatchQueue.main.async { self.fraction = total > 0 ? min(1, Double(done) / Double(total)) : 0 }
                    return self.cancelled.get()
                }
                if code != 0 {
                    let n = HDRerBridge.completed(root: root.path)
                    DispatchQueue.main.async {
                        if n >= 0 { self.completed = n }
                        self.status = self.cancelled.get() ? "Cancelled. Saved stages retained." : "Stage failed (\(code)). Earlier stages retained."
                    }
                    return
                }
                DispatchQueue.main.async {
                    self.completed = stage + 1; self.fraction = 1; self.status = self.labels[stage] + " saved."
                }
            }
        }
    }
}

struct StudioView: View {
    @StateObject private var studio = Studio()
    @State private var importing = false
    @State private var resetStage: Int?
    @State private var confirming = false
    @State private var confirmingClear = false
    @State private var showProjects = false

    var body: some View {
        NavigationStack {
            Form {
                Section("New project") {
                    Toggle("Standard inverse sRGB", isOn: $studio.srgb).disabled(studio.busy)
                    Text(studio.srgb ? "Explicit standard sRGB approximation" : "Estimate calibrated camera response").font(.caption)
                    Button("Import bracket photos") { importing = true }.disabled(studio.busy)
                    Text("Each new import creates a separate project. Existing files are retained.").font(.caption)
                }
                Section("Projects and storage") {
                    Text("\(studio.savedProjects.count) saved projects · \(studio.formatBytes(studio.freeBytes)) free")
                    if let current = studio.savedProjects.first(where: { $0.root == studio.project }) {
                        Text("Current project: \(studio.formatBytes(current.bytes))")
                    }
                    DisclosureGroup("Browse saved projects", isExpanded: $showProjects) {
                        ForEach(studio.savedProjects) { item in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(item.modified.formatted(date: .abbreviated, time: .shortened))
                                    Text("\(item.stages)/5 stages · \(studio.formatBytes(item.bytes))").font(.caption)
                                }
                                Spacer()
                                Button(item.root == studio.project ? "Current" : "Open") { studio.openProject(item) }
                                    .buttonStyle(.borderless)
                                    .disabled(studio.busy || item.root == studio.project)
                            }
                        }
                    }
                    Button("Clear generated files", role: .destructive) { confirmingClear = true }
                        .disabled(studio.busy || studio.project == nil)
                }
                Section("Processing") {
                    Text(studio.status)
                    if studio.busy {
                        ProgressView(value: studio.fraction)
                        Button("Request cancellation", role: .cancel) { studio.cancelled.set(true) }
                    }
                    if studio.project != nil {
                        Text("Saved stages: \(studio.completed) of 5")
                        ForEach(studio.labels.indices, id: \.self) { stage in
                            HStack {
                                Text("\(stage + 1). \(studio.labels[stage])")
                                Spacer()
                                Button(stage < studio.completed ? "Rerun" : stage == studio.completed ? "Run" : "Waiting") {
                                    if stage < studio.completed { resetStage = stage; confirming = true }
                                    else { studio.run(all: false) }
                                }
                                .buttonStyle(.borderless)
                                .disabled(studio.busy || stage > studio.completed)
                            }
                        }
                        Button("Run remaining stages") { studio.run(all: true) }.disabled(studio.busy || studio.completed == 5)
                    }
                }
                if let root = studio.project {
                    Section("Export") {
                        if studio.completed >= 4 {
                            ShareLink("Share HDR master", item: root.appendingPathComponent("master/panorama.hdr"))
                                .disabled(studio.busy)
                        }
                        if studio.completed >= 5 {
                            if let thumbnail = UIImage(contentsOfFile: root.appendingPathComponent("preview/thumbnail.png").path) {
                                Image(uiImage: thumbnail).resizable().scaledToFit().accessibilityLabel("Tone-mapped HDR preview")
                            }
                            ShareLink("Share PNG preview", item: root.appendingPathComponent("preview/preview.png"))
                                .disabled(studio.busy)
                        }
                        if studio.completed < 4 { Text("Complete the master stage first.").font(.caption) }
                    }
                }
                Section {
                    Text("Offline single-angle HDR development build. Keep the app open during processing. Completed stages survive interruptions. Panorama stitching and RAW import are not available yet.").font(.caption)
                }
            }
            .navigationTitle("HDRer")
            .onAppear { studio.refreshProjects() }
            .alert("Clear generated files?", isPresented: $confirmingClear) {
                Button("Clear", role: .destructive) { studio.clearGenerated() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All saved processing stages and local HDR/PNG results for the current project will be removed. Export important results first. Imported originals remain.")
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg, .png], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): studio.importPhotos(urls)
                case .failure(let error): studio.status = error.localizedDescription
                }
            }
            .confirmationDialog("Rerun this stage?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Rerun and remove later outputs", role: .destructive) {
                    if let stage = resetStage { studio.run(all: false, reset: stage) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Export anything you want to keep first. Imported originals are retained.")
            }
        }
    }
}
