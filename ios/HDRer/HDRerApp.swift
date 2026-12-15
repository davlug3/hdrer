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
            defer { DispatchQueue.main.async { self.busy = false } }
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

    var body: some View {
        NavigationStack {
            Form {
                Section("New project") {
                    Toggle("Standard inverse sRGB", isOn: $studio.srgb).disabled(studio.busy)
                    Text(studio.srgb ? "Explicit standard sRGB approximation" : "Estimate calibrated camera response").font(.caption)
                    Button("Import bracket photos") { importing = true }.disabled(studio.busy)
                    Text("Each new import creates a separate project. Existing files are retained.").font(.caption)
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
