package com.hdrer.personal

import android.net.Uri
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import java.io.File
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

object Native {
    init { System.loadLibrary("hdrer_jni") }
    external fun create(root: String, paths: Array<String>, method: Int): Int
    external fun createGrouped(root: String, paths: Array<String>, sizes: IntArray, method: Int): Int
    external fun createStack(root: String, paths: Array<String>, mode: Int): Int
    external fun completed(root: String): Int
    external fun run(root: String, stage: Int): Int
    external fun reset(root: String, stage: Int): Int
    @Volatile var callback: ((Int, Int) -> Boolean)? = null
    fun onProgress(done: Int, total: Int): Boolean = callback?.invoke(done, total) ?: false
}

class MainActivity : ComponentActivity() {
    private val stackModes = listOf("Average / noise reduction", "Majority consensus", "Clean plate")
    private var draftMode by mutableIntStateOf(-1)
    private var activeStack by mutableStateOf(false)
    private fun isStack(root: File): Boolean = runCatching {
        File(root, "project.txt").bufferedReader().use { it.readLine()?.startsWith("HDRER3 ") == true }
    }.getOrDefault(false)
    private val labels get() = if (activeStack)
        listOf("Register photos", "Prepare sRGB response", "Stack photos", "Write SDR master", "Generate preview")
        else listOf("Register exposures", "Shared camera response", "Merge / stitch HDR", "Write HDR master", "Generate preview")
    private var project by mutableStateOf<File?>(null)
    private var completed by mutableIntStateOf(0)
    private var busy by mutableStateOf(false)
    private var status by mutableStateOf("Add an angle containing 2–16 compatible exposure-bracketed JPEG or PNG photos.")
    private var fraction by mutableFloatStateOf(0f)
    private var srgb by mutableStateOf(false)
    private val cancelled = AtomicBoolean(false)
    private var exportFile: File? = null
    private data class SavedProject(val root: File, val stages: Int, val bytes: Long)
    private var savedProjects by mutableStateOf<List<SavedProject>>(emptyList())
    private var freeBytes by mutableLongStateOf(0L)
    private var draftGroups by mutableStateOf<List<List<File>>>(emptyList())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val saved = getPreferences(MODE_PRIVATE).getString("current", null)
        if (saved != null) {
            val root = File(filesDir, saved)
            val n = Native.completed(root.absolutePath)
            if (n >= 0) { project = root; activeStack = isStack(root); completed = n; status = "Saved project restored." }
        }
        refreshProjects()
        setContent { MaterialTheme { Surface(modifier = Modifier.fillMaxSize()) { Studio() } } }
    }

    private fun scanProjects(): List<SavedProject> = filesDir.listFiles().orEmpty()
        .filter { it.isDirectory && it.name.matches(Regex("project-[0-9a-fA-F-]{36}")) }
        .mapNotNull { root ->
            val stages = Native.completed(root.absolutePath)
            if (stages < 0) null else SavedProject(root, stages, root.walkTopDown().filter { it.isFile }.sumOf { it.length() })
        }.sortedByDescending { it.root.lastModified() }

    private fun refreshProjects() {
        thread(name = "hdrer-project-list") {
            val list = scanProjects()
            val free = filesDir.usableSpace
            runOnUiThread { if (!busy) { savedProjects = list; freeBytes = free } }
        }
    }

    private fun openProject(item: SavedProject) {
        if (busy) return
        val n = Native.completed(item.root.absolutePath)
        if (n < 0) { status = "Project unavailable."; refreshProjects(); return }
        project = item.root; activeStack = isStack(item.root); completed = n
        getPreferences(MODE_PRIVATE).edit().putString("current", item.root.name).apply()
        status = "Saved project opened."
    }

    private fun clearGenerated() {
        val root = project ?: return
        job("Clearing generated files…") {
            check(Native.reset(root.absolutePath, 0) == 0) { "Could not clear generated files." }
            runOnUiThread { completed = 0; status = "Generated files cleared. Imported originals retained." }
        }
    }

    private fun formatBytes(bytes: Long): String =
        android.text.format.Formatter.formatFileSize(this, bytes)

    private fun job(message: String, task: () -> Unit) {
        if (busy) return
        busy = true; cancelled.set(false); fraction = 0f; status = message
        thread(name = "hdrer-worker") {
            try { task() }
            catch (e: Exception) { runOnUiThread { status = e.message ?: "Processing failed." } }
            finally { Native.callback = null; runOnUiThread { busy = false; refreshProjects() } }
        }
    }

    private fun importPhotos(uris: List<Uri>) {
        if (uris.size !in 2..16) { status = "Select 2–16 photos."; return }
        if (draftMode >= 0 && draftGroups.isNotEmpty()) { status = "A stack uses one group of repeated photos."; return }
        if (draftGroups.size >= 16 || draftGroups.sumOf { it.size } + uris.size > 64) {
            status = "Maximum 16 angles and 64 photos per project."; return
        }
        val previous = draftGroups
        job("Copying bracket photos…") {
            val staging = File(cacheDir, "import-" + UUID.randomUUID()).apply { mkdirs() }
            var retain = false
            try {
                val paths = uris.mapIndexed { i, uri ->
                    if (cancelled.get()) error("Import cancelled.")
                    val file = File(staging, i.toString())
                    contentResolver.openInputStream(uri)?.use { input ->
                        file.outputStream().use { out ->
                            val buffer = ByteArray(1024 * 1024)
                            var total = 0L
                            while (true) {
                                if (cancelled.get()) error("Import cancelled.")
                                val n = input.read(buffer)
                                if (n < 0) break
                                total += n
                                require(total <= 256L * 1024 * 1024) { "Photo exceeds 256 MiB." }
                                out.write(buffer, 0, n)
                            }
                        }
                    } ?: error("Cannot read selected photo.")
                    file
                }
                if (cancelled.get()) error("Import cancelled.")
                retain = true
                runOnUiThread {
                    draftGroups = previous + listOf(paths)
                    status = if (draftMode >= 0) "Stack photos added. Create the project." else "Angle ${draftGroups.size} added. Add another angle or create the project."
                }
            } finally { if (!retain) staging.deleteRecursively() }
        }
    }

    private fun removeDraftGroup(index: Int) {
        if (busy || index !in draftGroups.indices) return
        val group = draftGroups[index]
        draftGroups = draftGroups.filterIndexed { i, _ -> i != index }
        job("Removing draft copies…") {
            group.firstOrNull()?.parentFile?.deleteRecursively()
            runOnUiThread { status = "Draft angle removed. Original photos are unchanged." }
        }
    }

    private fun createProject() {
        if (busy || draftGroups.isEmpty()) return
        val groups = draftGroups
        val method = if (srgb) 1 else 0
        val mode = draftMode
        if (mode >= 0 && groups.size != 1) { status = "Select one group for a stack."; return }
        job("Validating and saving project…") {
            val root = File(filesDir, "project-" + UUID.randomUUID())
            val paths = groups.flatten().map { it.absolutePath }.toTypedArray()
            val code = if (mode >= 0) Native.createStack(root.absolutePath, paths, mode)
                else Native.createGrouped(root.absolutePath, paths, groups.map { it.size }.toIntArray(), method)
            check(code == 0) { if (mode >= 0) "Stack rejected ($code). Use equal-exposure, same-size photos with compatible EXIF." else "Project rejected ($code). Check compatible EXIF metadata, orientation and distinct exposures in every angle." }
            getPreferences(MODE_PRIVATE).edit().putString("current", root.name).apply()
            groups.forEach { it.firstOrNull()?.parentFile?.deleteRecursively() }
            runOnUiThread {
                project = root; activeStack = mode >= 0; completed = 0; draftGroups = emptyList()
                status = if (mode >= 0) "SDR stack saved. Run registration first." else "Project saved with ${groups.size} angle(s). Run registration first."
            }
        }
    }

    private fun runStages(all: Boolean, reset: Int? = null) {
        val root = project ?: return
        val initial = reset ?: completed
        val stageLabels = labels
        job("Processing…") {
            if (reset != null) {
                check(Native.reset(root.absolutePath, reset) == 0) { "Could not reset stage." }
                runOnUiThread { completed = reset }
            }
            for (stage in initial until (if (all) stageLabels.size else initial + 1)) {
                if (cancelled.get()) break
                runOnUiThread { status = stageLabels[stage]; fraction = 0f }
                Native.callback = { done, total ->
                    runOnUiThread { fraction = if (total > 0) (done.toFloat() / total).coerceIn(0f, 1f) else 0f }
                    cancelled.get()
                }
                val code = Native.run(root.absolutePath, stage)
                if (code != 0) {
                    val n = Native.completed(root.absolutePath)
                    runOnUiThread {
                        if (n >= 0) completed = n
                        status = if (cancelled.get()) "Cancelled. Saved stages retained." else "Stage failed ($code). Earlier stages retained."
                    }
                    return@job
                }
                runOnUiThread { completed = stage + 1; fraction = 1f; status = "${stageLabels[stage]} saved." }
            }
        }
    }

    @Composable private fun Studio() {
        val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
            if (uris.isNotEmpty()) importPhotos(uris)
        }
        val exporter = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
            val file = exportFile
            if (uri != null && file != null) job("Exporting…") {
                contentResolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } }
                    ?: error("Cannot write destination.")
                runOnUiThread { status = "Exported ${file.name}." }
            }
        }
        var confirmReset by remember { mutableStateOf<Int?>(null) }
        var confirmClear by remember { mutableStateOf(false) }
        var showProjects by remember { mutableStateOf(false) }
        Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("HDRer", style = MaterialTheme.typography.headlineLarge)
            Text("Offline computational photography · development build", style = MaterialTheme.typography.bodyMedium)
            Card { Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("New project type", style = MaterialTheme.typography.titleMedium)
                for (mode in -1..2) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = draftMode == mode, onClick = { draftMode = mode }, enabled = !busy && draftGroups.isEmpty())
                        Text(if (mode < 0) "HDR / planar panorama" else stackModes[mode])
                    }
                }
                if (draftMode < 0) {
                Text("Camera response for new projects")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = srgb, onCheckedChange = { srgb = it }, enabled = !busy)
                    Spacer(Modifier.width(8.dp)); Text(if (srgb) "Standard inverse sRGB" else "Calibrated Debevec")
                }
                Text("Select all brackets for one viewing angle at a time. Use overlapping angles for a panorama.")
                } else Text("Select 2–16 repeated JPEG/PNG photos with the same exposure, camera and dimensions. Output is SDR. Consensus needs repeated background observations; persistent objects may remain.")
                for ((index, group) in draftGroups.withIndex()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(if (draftMode >= 0) "Stack · ${group.size} photos" else "Angle ${index + 1} · ${group.size} photos", modifier = Modifier.weight(1f))
                        TextButton(onClick = { removeDraftGroup(index) }, enabled = !busy) { Text("Remove") }
                    }
                }
                OutlinedButton(onClick = { picker.launch(arrayOf("image/jpeg", "image/png")) },
                    enabled = !busy && (draftMode < 0 || draftGroups.isEmpty()) && draftGroups.size < 16 && draftGroups.sumOf { it.size } < 64) {
                    Text(if (draftMode >= 0) "Select stack photos" else "Add angle")
                }
                Button(onClick = { createProject() }, enabled = !busy && draftGroups.isNotEmpty()) {
                    Text(if (draftMode >= 0) "Create SDR stack" else if (draftGroups.size > 1) "Create planar panorama" else "Create HDR project")
                }
                Text("Draft copies are temporary until the project is created. Saved projects are not overwritten.")
            } }
            Card {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("Projects and storage", style = MaterialTheme.typography.titleMedium)
                    Text("${savedProjects.size} saved projects · ${formatBytes(freeBytes)} free")
                    savedProjects.firstOrNull { it.root == project }?.let { Text("Current project: ${formatBytes(it.bytes)}") }
                    OutlinedButton(onClick = { showProjects = !showProjects; refreshProjects() }, enabled = !busy) {
                        Text(if (showProjects) "Hide projects" else "Browse saved projects")
                    }
                    if (showProjects) for (item in savedProjects) {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(java.text.DateFormat.getDateTimeInstance().format(java.util.Date(item.root.lastModified())))
                                Text("${item.stages}/5 stages · ${formatBytes(item.bytes)}", style = MaterialTheme.typography.bodySmall)
                            }
                            TextButton(onClick = { openProject(item) }, enabled = !busy && item.root != project) {
                                Text(if (item.root == project) "Current" else "Open")
                            }
                        }
                    }
                    OutlinedButton(onClick = { confirmClear = true }, enabled = !busy && project != null) { Text("Clear generated files") }
                }
            }
            Text(status)
            if (busy) {
                LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                OutlinedButton(onClick = { cancelled.set(true) }) { Text("Request cancellation") }
            }
            if (project != null) {
                Text("Saved stages: $completed of 5", style = MaterialTheme.typography.titleLarge)
                for ((i, label) in labels.withIndex()) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("${i + 1}. $label", modifier = Modifier.weight(1f))
                        OutlinedButton(enabled = !busy && i <= completed, onClick = {
                            if (i < completed) confirmReset = i else runStages(false)
                        }) { Text(if (i < completed) "Rerun" else if (i == completed) "Run" else "Waiting") }
                    }
                }
                Button(enabled = !busy && completed < 5, onClick = { runStages(true) }) { Text("Run remaining stages") }
                if (completed >= 4) OutlinedButton(enabled = !busy, onClick = {
                    val name = if (activeStack) "stack.png" else "panorama.hdr"
                    exportFile = File(project, "master/$name"); exporter.launch(name)
                }) { Text(if (activeStack) "Export 16-bit SDR master" else "Export HDR master") }
                if (completed >= 5) {
                    val thumbnail = remember(project, completed, busy) {
                        BitmapFactory.decodeFile(File(project, "preview/thumbnail.png").absolutePath)?.asImageBitmap()
                    }
                    thumbnail?.let { Image(it, contentDescription = if (activeStack) "SDR stack preview" else "Tone-mapped HDR preview",
                        modifier = Modifier.fillMaxWidth().heightIn(max = 420.dp), contentScale = ContentScale.Fit) }
                }
                if (completed >= 5) OutlinedButton(enabled = !busy, onClick = {
                    exportFile = File(project, "preview/preview.png"); exporter.launch("preview.png")
                }) { Text("Export PNG preview") }
            }
            Text("Keep the app open during processing. Completed stages survive an interruption. Panoramas use experimental planar feather blending. RAW and spherical projection are not available yet.",
                style = MaterialTheme.typography.bodySmall)
        }
        if (confirmClear) {
            AlertDialog(onDismissRequest = { confirmClear = false }, title = { Text("Clear generated files?") },
                text = { Text("All processing stages, cached images and local HDR/PNG results for the current project will be removed. Export important results first. Imported originals remain.") },
                confirmButton = { TextButton(onClick = { confirmClear = false; clearGenerated() }) { Text("Clear") } },
                dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } })
        }
        confirmReset?.let { stage ->
            AlertDialog(onDismissRequest = { confirmReset = null }, title = { Text("Rerun ${labels[stage]}?") },
                text = { Text("This replaces this stage and later generated files. Export anything you want to keep first. Original photos are retained.") },
                confirmButton = { TextButton(onClick = { confirmReset = null; runStages(false, stage) }) { Text("Rerun") } },
                dismissButton = { TextButton(onClick = { confirmReset = null }) { Text("Cancel") } })
        }
    }
}
