package com.hdrer.personal

import android.net.Uri
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.ui.semantics.Role
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalContext
import android.os.Build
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
    external fun createRotational(root: String, paths: Array<String>, sizes: IntArray, method: Int, projection: Int, focalRatio: Double): Int
    external fun createCalibrated(root: String, paths: Array<String>, sizes: IntArray, method: Int, projection: Int, profile: DoubleArray): Int
    external fun createGrouped(root: String, paths: Array<String>, sizes: IntArray, method: Int): Int
    external fun analyze(paths: Array<String>): IntArray?
    external fun createStack(root: String, paths: Array<String>, mode: Int): Int
    external fun completed(root: String): Int
    external fun run(root: String, stage: Int): Int
    external fun reset(root: String, stage: Int): Int
    @Volatile var callback: ((Int, Int) -> Boolean)? = null
    fun onProgress(done: Int, total: Int): Boolean = callback?.invoke(done, total) ?: false
}

class MainActivity : ComponentActivity() {
    private val stackModes = listOf("Average / noise reduction", "Majority consensus", "Clean plate")
    private var projection by mutableIntStateOf(-1)
    private var lensProfileEnabled by mutableStateOf(false)
    private var lensProfileText by mutableStateOf("")
    private var focalRatioText by mutableStateOf("")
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
    private var autoReview by mutableStateOf(false)
    private var draftGroups by mutableStateOf<List<List<File>>>(emptyList())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val saved = getPreferences(MODE_PRIVATE).getString("current", null)
        if (saved != null) {
            val root = File(filesDir, saved)
            val n = Native.completed(root.absolutePath)
            if (n >= 0) { project = root; activeStack = isStack(root); completed = n; status = "Saved project restored." }
        }
        refreshProjects()
        setContent {
            val dark = isSystemInDarkTheme()
            val context = LocalContext.current
            val colors = if (Build.VERSION.SDK_INT >= 31) {
                if (dark) dynamicDarkColorScheme(context) else dynamicLightColorScheme(context)
            } else if (dark) darkColorScheme() else lightColorScheme()
            MaterialTheme(colorScheme = colors) { Surface(Modifier.fillMaxSize()) { Studio() } }
        }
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

    private fun importPhotos(uris: List<Uri>, automatic: Boolean = false) {
        if (automatic && draftGroups.isNotEmpty()) return
        if (uris.size !in 2..(if (automatic) 24 else 16)) { status = if (automatic) "Select 2–24 photos." else "Select 2–16 photos."; return }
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
                if (automatic) {
                    Native.callback = { done, total ->
                        runOnUiThread { status = "Analyzing photos…"; fraction = if (total > 0) done.toFloat()/total else 0f }
                        cancelled.get()
                    }
                    val result = Native.analyze(paths.map { it.absolutePath }.toTypedArray())
                        ?: error(if (cancelled.get()) "Analysis cancelled." else "Analysis failed. Try manual import.")
                    check(result.size == 2 + paths.size * 2)
                    val groups = paths.indices.filter { result[2 + paths.size + it] < 0 }
                        .groupBy { result[2 + it] }.toSortedMap().values.map { indices -> indices.map { paths[it] } }
                    check(groups.isNotEmpty())
                    retain = true
                    runOnUiThread {
                        draftGroups = groups; autoReview = true
                        draftMode = if (result[0] == 3) 0 else -1
                        val recommendation = listOf("Manual review required", "HDR suggested", "HDR panorama suggested", "SDR stack suggested").getOrElse(result[0]) { "Manual review required" }
                        status = "$recommendation. Review ${groups.size} group(s). ${result[1]} exact duplicate(s) excluded. Originals retained."
                    }
                    return@job
                }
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
        val retainedParents = draftGroups.flatten().mapNotNull { it.parentFile }.toSet()
        if (draftGroups.isEmpty()) autoReview = false
        job("Removing draft copies…") {
            group.mapNotNull { it.parentFile }.distinct().filterNot { it in retainedParents }.forEach { it.deleteRecursively() }
            runOnUiThread { status = "Draft angle removed. Original photos are unchanged." }
        }
    }

    private fun movePhoto(group: Int, index: Int, destination: Int) {
        if (busy || !autoReview || group !in draftGroups.indices || destination == group) return
        val groups = draftGroups.map { it.toMutableList() }.toMutableList()
        if (index !in groups[group].indices || destination !in 0..groups.size) return
        if (destination == groups.size) groups.add(mutableListOf())
        if (groups[destination].size >= 16) { status = "Maximum 16 photos per group."; return }
        groups[destination].add(groups[group].removeAt(index))
        draftGroups = groups.filter { it.isNotEmpty() }
        status = "Group assignment updated. Review all photos before creating."
    }

    private fun createProject() {
        if (busy || draftGroups.isEmpty()) return
        val groups = draftGroups
        if (groups.size > 16 || groups.any { it.size !in 2..16 }) { status = "Each group must have 2–16 photos; maximum 16 groups."; return }
        val method = if (srgb) 1 else 0
        val mode = draftMode
        val selectedProjection = if (mode < 0) projection else -1
        val focalRatio = if (focalRatioText.isBlank()) 0.0 else focalRatioText.trim().toDoubleOrNull()
        val profile = if (selectedProjection >= 0 && lensProfileEnabled) {
            val values = lensProfileText.trim().split(Regex("[,\\s]+")).map { it.toDoubleOrNull() }
            if (values.size != 11 || values.any { it == null || !it.isFinite() }) {
                status = "Enter all 11 calibrated lens values in the displayed order."; return
            }
            values.map { it!! }.toDoubleArray()
        } else null
        if (profile != null && (profile[0] !in 1.0..32766.0 || profile[1] !in 1.0..32766.0 || profile[0] % 1 != 0.0 || profile[1] % 1 != 0.0 || profile[2] <= 0 || profile[3] <= 0 || profile.drop(6).any { kotlin.math.abs(it) > 3 })) {
            status = "Invalid lens dimensions, focal lengths or distortion coefficients."; return
        }
        if (selectedProjection >= 0 && groups.size < 2) { status = "Add at least two angles."; return }
        if (selectedProjection >= 0 && profile == null && (groups.size < 2 || focalRatio == null || !focalRatio.isFinite() || (focalRatio != 0.0 && focalRatio !in 0.15..10.0))) {
            status = "Rotational panoramas require at least two angles. Leave focal ratio blank for auto, or enter 0.15–10."; return
        }
        if (mode >= 0 && groups.size != 1) { status = "Select one group for a stack."; return }
        job("Validating and saving project…") {
            val root = File(filesDir, "project-" + UUID.randomUUID())
            val paths = groups.flatten().map { it.absolutePath }.toTypedArray()
            val code = if (mode >= 0) Native.createStack(root.absolutePath, paths, mode)
                else if (profile != null) Native.createCalibrated(root.absolutePath, paths, groups.map { it.size }.toIntArray(), method, selectedProjection, profile)
                else if (selectedProjection >= 0) Native.createRotational(root.absolutePath, paths, groups.map { it.size }.toIntArray(), method, selectedProjection, focalRatio!!)
                else Native.createGrouped(root.absolutePath, paths, groups.map { it.size }.toIntArray(), method)
            check(code == 0) { if (mode >= 0) "Stack rejected ($code). Use equal-exposure, same-size photos with compatible EXIF." else "Project rejected ($code). Check compatible EXIF metadata, orientation and distinct exposures in every angle." }
            getPreferences(MODE_PRIVATE).edit().putString("current", root.name).apply()
            groups.flatten().mapNotNull { it.parentFile }.distinct().forEach { it.deleteRecursively() }
            runOnUiThread {
                project = root; activeStack = mode >= 0; completed = 0; draftGroups = emptyList(); autoReview = false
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
        var autoImport by rememberSaveable { mutableStateOf(false) }
        val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
            if (uris.isNotEmpty()) importPhotos(uris, autoImport)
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
        var showProjects by rememberSaveable { mutableStateOf(false) }
        var tab by rememberSaveable { mutableIntStateOf(if (project == null) 0 else 1) }
        LaunchedEffect(project) { if (project != null) tab = 1 }
        val tabs = listOf("New", "Process", "Projects")
        BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
            val wide = maxWidth >= 840.dp
            Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
                Text("HDRer", style = MaterialTheme.typography.headlineMedium, modifier = Modifier.padding(top = 12.dp))
                Text("Offline photo studio", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                TabRow(selectedTabIndex = tab) {
                    tabs.forEachIndexed { index, title ->
                        Tab(selected = tab == index, onClick = { tab = index }, text = { Text(title) })
                    }
                }
                if (busy) LinearProgressIndicator(progress = { fraction }, modifier = Modifier.fillMaxWidth())
                Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = MaterialTheme.shapes.medium,
                    modifier = Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
                    Column(Modifier.padding(12.dp)) {
                        Text(status, style = MaterialTheme.typography.bodyMedium)
                        if (busy) TextButton(onClick = { cancelled.set(true) }) { Text("Cancel operation") }
                    }
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
                    key(tab) {
                    Column(Modifier.widthIn(max = if (wide) 800.dp else 600.dp).fillMaxWidth().verticalScroll(rememberScrollState()).padding(bottom = 20.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (tab == 0) Card(Modifier.fillMaxWidth()) { Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("1. Choose a workflow", style = MaterialTheme.typography.titleLarge)
                Column(Modifier.selectableGroup()) {
                for (mode in -1..2) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(selected = draftMode == mode, enabled = !busy && (draftGroups.isEmpty() || autoReview), role = Role.RadioButton, onClick = { draftMode = mode }).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = draftMode == mode, onClick = null, enabled = !busy && (draftGroups.isEmpty() || autoReview))
                        Spacer(Modifier.width(12.dp))
                        Text(if (mode < 0) "HDR / planar panorama" else stackModes[mode])
                    }
                }
                }
                if (draftMode < 0) {
                Text("Panorama projection", style = MaterialTheme.typography.titleMedium)
                Column(Modifier.selectableGroup()) {
                for (option in -1..1) {
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(selected = projection == option, enabled = !busy, role = Role.RadioButton, onClick = { projection = option }).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = projection == option, onClick = null, enabled = !busy)
                        Spacer(Modifier.width(12.dp))
                        Text(when(option) { 0 -> "Spherical (experimental)"; 1 -> "Cylindrical (experimental)"; else -> "Planar" })
                    }
                }
                }
                if (projection >= 0) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Switch(checked = lensProfileEnabled, onCheckedChange = { lensProfileEnabled = it }, enabled = !busy)
                        Spacer(Modifier.width(8.dp)); Text("Use calibrated lens profile")
                    }
                    if (lensProfileEnabled) {
                        OutlinedTextField(value = lensProfileText, onValueChange = { lensProfileText = it }, enabled = !busy,
                            label = { Text("Calibrated lens values") }, modifier = Modifier.fillMaxWidth())
                        Text("Enter width, height, fx, fy, cx, cy, k1, k2, p1, p2, k3 separated by commas or spaces. Use measured calibration for the same lens and native image size in every angle.")
                    } else {
                    OutlinedTextField(value = focalRatioText, onValueChange = { focalRatioText = it }, enabled = !busy,
                        singleLine = true, label = { Text("Focal ratio (blank = auto)") },
                        modifier = Modifier.fillMaxWidth())
                    Text("Leave blank for experimental automatic calibration. Manual: focal pixels / encoded width, e.g. 3000 / 4000 = 0.75. Same lens and framing required.")
                    }
                }
                Text("Camera response for new projects")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = srgb, onCheckedChange = { srgb = it }, enabled = !busy)
                    Spacer(Modifier.width(8.dp)); Text(if (srgb) "Standard inverse sRGB" else "Calibrated Debevec")
                }
                Text("Select all brackets for one viewing angle at a time. Use overlapping angles for a panorama.")
                } else Text("Select 2–16 repeated JPEG/PNG photos with the same exposure, camera and dimensions. Output is SDR. Consensus needs repeated background observations; persistent objects may remain.")
                HorizontalDivider()
                Text("2. Import and review photos", style = MaterialTheme.typography.titleLarge)
                OutlinedButton(modifier = Modifier.fillMaxWidth(), onClick = { autoImport = true; picker.launch(arrayOf("image/jpeg", "image/png")) }, enabled = !busy && draftGroups.isEmpty()) { Text("Analyze unordered photos") }
                for ((index, group) in draftGroups.withIndex()) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(if (draftMode >= 0) "Stack · ${group.size} photos" else "Angle ${index + 1} · ${group.size} photos", modifier = Modifier.weight(1f))
                        TextButton(onClick = { removeDraftGroup(index) }, enabled = !busy) { Text("Remove") }
                    }
                    if (autoReview) for ((photoIndex, photo) in group.withIndex()) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            val thumb = remember(photo) { val opts = BitmapFactory.Options().apply { inSampleSize = 16 }; BitmapFactory.decodeFile(photo.absolutePath, opts)?.asImageBitmap() }
                            thumb?.let { Image(it, "Photo ${photo.name}", Modifier.size(64.dp), contentScale = ContentScale.Fit) }
                            Column(Modifier.weight(1f)) {
                                Text("Photo ${photo.name}")
                                var expanded by remember { mutableStateOf(false) }
                                TextButton(onClick = { expanded = true }, enabled = !busy) { Text("Move to group") }
                                DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                                    for (target in 0..draftGroups.size) if (target != index) DropdownMenuItem(text = { Text(if (target == draftGroups.size) "New group" else "Group ${target + 1}") }, onClick = { expanded = false; movePhoto(index, photoIndex, target) })
                                }
                            }
                        }
                    }
                }
                OutlinedButton(modifier = Modifier.fillMaxWidth(), onClick = { autoImport = false; picker.launch(arrayOf("image/jpeg", "image/png")) },
                    enabled = !busy && (draftMode < 0 || draftGroups.isEmpty()) && draftGroups.size < 16 && draftGroups.sumOf { it.size } < 64) {
                    Text(if (draftMode >= 0) "Select stack photos" else "Add angle")
                }
                Button(modifier = Modifier.fillMaxWidth(), onClick = { createProject() }, enabled = !busy && draftGroups.isNotEmpty()) {
                    Text(if (draftMode >= 0) "Create SDR stack" else if (projection == 0) "Create spherical panorama" else if (projection == 1) "Create cylindrical panorama" else if (draftGroups.size > 1) "Create planar panorama" else "Create HDR project")
                }
                Text("Draft copies are temporary until the project is created. Saved projects are not overwritten.")
            } }
            if (tab == 2) Card(Modifier.fillMaxWidth()) {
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
                            TextButton(onClick = { openProject(item); tab = 1 }, enabled = !busy && item.root != project) {
                                Text(if (item.root == project) "Current" else "Open")
                            }
                        }
                    }
                    OutlinedButton(onClick = { confirmClear = true }, enabled = !busy && project != null) { Text("Clear generated files") }
                }
            }
            if (tab == 1 && project == null) {
                Text("No project selected", style = MaterialTheme.typography.titleLarge)
                Text("Create a project or open one from Projects.")
                Button(onClick = { tab = 0 }) { Text("New project") }
            }
            if (tab == 1 && project != null) {
                Text("Processing", style = MaterialTheme.typography.titleLarge)
                Text("$completed of 5 stages saved", style = MaterialTheme.typography.bodyMedium)
                LinearProgressIndicator(progress = { completed / 5f }, modifier = Modifier.fillMaxWidth())
                for ((i, label) in labels.withIndex()) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                        Text("${i + 1}. $label", modifier = Modifier.weight(1f))
                        OutlinedButton(enabled = !busy && i <= completed, onClick = {
                            if (i < completed) confirmReset = i else runStages(false)
                        }) { Text(if (i < completed) "Rerun" else if (i == completed) "Run" else "Waiting") }
                    }
                }
                Button(modifier = Modifier.fillMaxWidth(), enabled = !busy && completed < 5, onClick = { runStages(true) }) { Text("Run remaining stages") }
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
            if (tab == 1) Text("Keep the app open during processing. Completed stages survive an interruption. Panoramas use experimental feather blending. Rotational projections support partial views and experimental horizontal 360° rings. Polar coverage is unsupported. RAW is not available yet.",
                style = MaterialTheme.typography.bodySmall)
                    }
                    }
                }
            }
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
