import SwiftUI
import UniformTypeIdentifiers
import Foundation
import UIKit
import ImageIO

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
    let stackModes = ["Average / noise reduction", "Majority consensus", "Clean plate"]
    @Published var projection = -1
    @Published var focalRatioText = ""
    @Published var draftMode = -1
    @Published var activeStack = false
    private func isStack(_ root: URL) -> Bool {
        guard let data = try? String(contentsOf: root.appendingPathComponent("project.txt"), encoding: .utf8) else { return false }
        return data.hasPrefix("HDRER3 ")
    }
    var labels: [String] {
        activeStack ? ["Register photos", "Prepare sRGB response", "Stack photos", "Write SDR master", "Generate preview"] :
        ["Register exposures", "Shared camera response", "Merge / stitch HDR", "Write HDR master", "Generate preview"]
    }
    @Published var project: URL?
    @Published var completed = 0
    @Published var busy = false
    @Published var status = "Add an angle containing 2–16 compatible exposure-bracketed JPEG or PNG photos."
    @Published var fraction = 0.0
    @Published var srgb = false
    @Published var autoReview = false
    @Published var draftGroups: [[URL]] = []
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
            if n >= 0 { project = root; activeStack = isStack(root); completed = n; status = "Saved project restored." }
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
        project = item.root; activeStack = isStack(item.root); completed = n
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

    func importPhotos(_ urls: [URL], automatic: Bool = false) {
        guard !busy else { return }
        guard !automatic || draftGroups.isEmpty else { return }
        guard (2...(automatic ? 24 : 16)).contains(urls.count) else { status = automatic ? "Select 2–24 photos." : "Select 2–16 photos."; return }
        guard draftMode < 0 || draftGroups.isEmpty else { status = "A stack uses one group of repeated photos."; return }
        guard draftGroups.count < 16, draftGroups.flatMap({ $0 }).count + urls.count <= 64 else {
            status = "Maximum 16 angles and 64 photos per project."; return
        }
        busy = true; cancelled.set(false); fraction = 0; status = "Copying bracket photos…"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hdrer-import-" + UUID().uuidString)
        DispatchQueue.global(qos: .userInitiated).async {
            let manager = FileManager.default
            do {
                try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                var copies: [URL] = []
                for (i, url) in urls.enumerated() {
                    if self.cancelled.get() { throw CocoaError(.userCancelled) }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard info.isRegularFile == true, let size = info.fileSize, size <= 256 * 1024 * 1024 else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    let dest = directory.appendingPathComponent(String(i))
                    try manager.copyItem(at: url, to: dest)
                    copies.append(dest)
                }
                if self.cancelled.get() { throw CocoaError(.userCancelled) }
                if automatic {
                    guard let result = HDRerBridge.analyze(paths: copies.map(\.path), progress: { done, total in
                        DispatchQueue.main.async { self.status = "Analyzing photos…"; self.fraction = total > 0 ? Double(done)/Double(total) : 0 }
                        return self.cancelled.get()
                    }), result.count == 2 + copies.count * 2 else { throw CocoaError(.fileReadCorruptFile) }
                    let n = copies.count
                    let groups = Dictionary(grouping: copies.indices.filter { result[2+n+$0].intValue < 0 }, by: { result[2+$0].intValue })
                    let reviewed = groups.keys.sorted().map { key in groups[key]!.map { copies[$0] } }
                    DispatchQueue.main.async {
                        self.busy = false; self.draftGroups = reviewed; self.autoReview = true
                        self.draftMode = result[0].intValue == 3 ? 0 : -1
                        let recommendation = ["Manual review required", "HDR suggested", "HDR panorama suggested", "SDR stack suggested"][min(3, max(0, result[0].intValue))]
                        self.status = "\(recommendation). Review \(reviewed.count) group(s). \(result[1]) exact duplicate(s) excluded. Originals retained."
                    }
                    return
                }
                let group = copies
                DispatchQueue.main.async {
                    self.busy = false
                    self.draftGroups.append(group)
                    self.status = self.draftMode >= 0 ? "Stack photos added. Create the project." : "Angle \(self.draftGroups.count) added. Add another angle or create the project."
                }
            } catch {
                try? manager.removeItem(at: directory)
                DispatchQueue.main.async { self.busy = false; self.status = error.localizedDescription }
            }
        }
    }

    func removeDraftGroup(_ index: Int) {
        guard !busy, draftGroups.indices.contains(index) else { return }
        let group = draftGroups.remove(at: index)
        let retained = Set(draftGroups.flatMap { $0 }.map { $0.deletingLastPathComponent() })
        if draftGroups.isEmpty { autoReview = false }
        busy = true; status = "Removing draft copies…"
        DispatchQueue.global(qos: .utility).async {
            for directory in Set(group.map { $0.deletingLastPathComponent() }).subtracting(retained) { try? FileManager.default.removeItem(at: directory) }
            DispatchQueue.main.async { self.busy = false; self.status = "Draft angle removed. Original photos are unchanged." }
        }
    }

    func movePhoto(group: Int, index: Int, destination: Int) {
        guard !busy, autoReview, draftGroups.indices.contains(group), draftGroups[group].indices.contains(index),
              destination >= 0, destination <= draftGroups.count, destination != group else { return }
        var groups = draftGroups
        if destination == groups.count { groups.append([]) }
        guard groups[destination].count < 16 else { status = "Maximum 16 photos per group."; return }
        let photo = groups[group].remove(at: index)
        groups[destination].append(photo)
        draftGroups = groups.filter { !$0.isEmpty }
        status = "Group assignment updated. Review all photos before creating."
    }

    func createProject() {
        guard !busy else { return }
        guard !draftGroups.isEmpty else { return }
        let groups = draftGroups
        guard groups.count <= 16, groups.allSatisfy({ (2...16).contains($0.count) }) else { status = "Each group must have 2–16 photos; maximum 16 groups."; return }
        let mode = draftMode
        let selectedProjection = mode < 0 ? projection : -1
        let focalInput = focalRatioText.trimmingCharacters(in: .whitespacesAndNewlines)
        let focalRatio = focalInput.isEmpty ? 0 : (Double(focalInput) ?? -1)
        guard selectedProjection < 0 || (groups.count >= 2 && focalRatio.isFinite && (focalRatio == 0 || (0.15...10.0).contains(focalRatio))) else { status = "Rotational panoramas require at least two angles. Leave focal ratio blank for auto, or enter 0.15–10."; return }
        guard mode < 0 || groups.count == 1 else { status = "Select one group for a stack."; return }
        busy = true; cancelled.set(false); fraction = 0; status = "Validating and saving project…"
        let root = projectsDirectory.appendingPathComponent("project-" + UUID().uuidString)
        let method = srgb ? 1 : 0
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard !self.cancelled.get() else {
                    DispatchQueue.main.async { self.busy = false; self.status = "Import cancelled." }; return
                }
                let paths = groups.flatMap { $0 }.map(\.path)
                let sizes = groups.map { NSNumber(value: $0.count) }
                let code: Int
                if mode >= 0 { code = HDRerBridge.createStack(root: root.path, paths: paths, mode: mode) }
                else if selectedProjection >= 0 { code = HDRerBridge.createRotational(root: root.path, paths: paths, groupSizes: sizes, method: method, projection: selectedProjection, focalRatio: focalRatio) }
                else { code = HDRerBridge.createGrouped(root: root.path, paths: paths, groupSizes: sizes, method: method) }
                if code == 0 {
                    for directory in Set(groups.flatMap { $0 }.map { $0.deletingLastPathComponent() }) { try? FileManager.default.removeItem(at: directory) }
                }
                DispatchQueue.main.async {
                    self.busy = false
                    if code == 0 {
                        self.project = root; self.activeStack = mode >= 0; self.completed = 0; self.draftGroups = []; self.autoReview = false
                        UserDefaults.standard.set(root.lastPathComponent, forKey: "currentProject")
                        self.status = mode >= 0 ? "SDR stack saved. Run registration first." : "Project saved with \(groups.count) angle(s). Run registration first."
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
        let stageLabels = labels
        guard start < stageLabels.count else { return }
        busy = true; cancelled.set(false); fraction = 0; status = "Processing…"
        DispatchQueue.global(qos: .userInitiated).async {
            defer { DispatchQueue.main.async { self.busy = false; self.refreshProjects() } }
            if let reset {
                guard HDRerBridge.reset(root: root.path, stage: reset) == 0 else {
                    DispatchQueue.main.async { self.status = "Could not reset stage." }; return
                }
                DispatchQueue.main.async { self.completed = reset }
            }
            for stage in start..<(all ? stageLabels.count : start + 1) {
                if self.cancelled.get() { break }
                DispatchQueue.main.async { self.status = stageLabels[stage]; self.fraction = 0 }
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
                    self.completed = stage + 1; self.fraction = 1; self.status = stageLabels[stage] + " saved."
                }
            }
        }
    }
}

private struct ReviewThumbnail: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: 64, height: 64)
        .task(id: url) {
            image = nil
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceThumbnailMaxPixelSize: 128,
                           kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            if let source, let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
                image = UIImage(cgImage: cg)
            }
        }
    }
}
struct StudioView: View {
    @StateObject private var studio = Studio()
    @State private var importing = false
    @State private var autoImport = false
    @State private var resetStage: Int?
    @State private var confirming = false
    @State private var confirmingClear = false
    @State private var showProjects = false

    var body: some View {
        NavigationStack {
            Form {
                Section("New project") {
                    Picker("Project type", selection: $studio.draftMode) {
                        Text("HDR / planar panorama").tag(-1)
                        ForEach(studio.stackModes.indices, id: \.self) { i in Text(studio.stackModes[i]).tag(i) }
                    }.disabled(studio.busy || (!studio.draftGroups.isEmpty && !studio.autoReview))
                    if studio.draftMode < 0 {
                    Picker("Panorama projection", selection: $studio.projection) {
                        Text("Planar").tag(-1)
                        Text("Spherical (experimental)").tag(0)
                        Text("Cylindrical (experimental)").tag(1)
                    }.disabled(studio.busy)
                    if studio.projection >= 0 {
                        TextField("Focal ratio (blank = auto)", text: $studio.focalRatioText).keyboardType(.decimalPad).disabled(studio.busy)
                        Text("Leave blank for experimental automatic calibration. Manual: focal pixels / encoded width, e.g. 3000 / 4000 = 0.75. Same lens and framing required.").font(.caption)
                    }
                    Toggle("Standard inverse sRGB", isOn: $studio.srgb).disabled(studio.busy)
                    Text(studio.srgb ? "Explicit standard sRGB approximation" : "Estimate calibrated camera response").font(.caption)
                    Text("Select all brackets for one viewing angle at a time. Use overlapping angles for a panorama.").font(.caption)
                    } else {
                        Text("Select 2–16 repeated JPEG/PNG photos with the same exposure, camera and dimensions. Output is SDR. Persistent objects may remain.").font(.caption)
                    }
                    Button("Analyze unordered photos") { autoImport = true; importing = true }.disabled(studio.busy || !studio.draftGroups.isEmpty)
                    ForEach(studio.draftGroups.indices, id: \.self) { index in
                        HStack {
                            Text(studio.draftMode >= 0 ? "Stack · \(studio.draftGroups[index].count) photos" : "Angle \(index + 1) · \(studio.draftGroups[index].count) photos")
                            Spacer()
                            Button("Remove") { studio.removeDraftGroup(index) }.buttonStyle(.borderless).disabled(studio.busy)
                        }
                        if studio.autoReview {
                            ForEach(studio.draftGroups[index].indices, id: \.self) { photoIndex in
                                let url = studio.draftGroups[index][photoIndex]
                                HStack {
                                    ReviewThumbnail(url: url)
                                    Text("Photo " + url.lastPathComponent)
                                    Spacer()
                                    Menu("Move to group") {
                                        ForEach(0...studio.draftGroups.count, id: \.self) { target in
                                            if target != index {
                                                Button(target == studio.draftGroups.count ? "New group" : "Group \(target+1)") { studio.movePhoto(group: index, index: photoIndex, destination: target) }
                                            }
                                        }
                                    }.disabled(studio.busy)
                                }
                            }
                        }
                    }
                    Button(studio.draftMode >= 0 ? "Select stack photos" : "Add angle") { autoImport = false; importing = true }
                        .disabled(studio.busy || (studio.draftMode >= 0 && !studio.draftGroups.isEmpty) || studio.draftGroups.count >= 16 || studio.draftGroups.flatMap { $0 }.count >= 64)
                    Button(studio.draftMode >= 0 ? "Create SDR stack" : studio.projection == 0 ? "Create spherical panorama" : studio.projection == 1 ? "Create cylindrical panorama" : studio.draftGroups.count > 1 ? "Create planar panorama" : "Create HDR project") { studio.createProject() }
                        .disabled(studio.busy || studio.draftGroups.isEmpty)
                    Text("Draft copies are temporary until the project is created. Saved projects are not overwritten.").font(.caption)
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
                            ShareLink(studio.activeStack ? "Share 16-bit SDR master" : "Share HDR master", item: root.appendingPathComponent(studio.activeStack ? "master/stack.png" : "master/panorama.hdr"))
                                .disabled(studio.busy)
                        }
                        if studio.completed >= 5 {
                            if let thumbnail = UIImage(contentsOfFile: root.appendingPathComponent("preview/thumbnail.png").path) {
                                Image(uiImage: thumbnail).resizable().scaledToFit().accessibilityLabel(studio.activeStack ? "SDR stack preview" : "Tone-mapped HDR preview")
                            }
                            ShareLink("Share PNG preview", item: root.appendingPathComponent("preview/preview.png"))
                                .disabled(studio.busy)
                        }
                        if studio.completed < 4 { Text("Complete the master stage first.").font(.caption) }
                    }
                }
                Section {
                    Text("Offline computational photography development build. Keep the app open during processing. Completed stages survive interruptions. Panoramas use experimental feather blending. Rotational projections support partial views and experimental horizontal 360° rings. Polar coverage is unsupported. RAW is not available yet.").font(.caption)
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
                case .success(let urls): studio.importPhotos(urls, automatic: autoImport)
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
