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
    external fun completed(root: String): Int
    external fun run(root: String, stage: Int): Int
    external fun reset(root: String, stage: Int): Int
    @Volatile var callback: ((Int, Int) -> Boolean)? = null
    fun onProgress(done: Int, total: Int): Boolean = callback?.invoke(done, total) ?: false
}

class MainActivity : ComponentActivity() {
    private val labels = listOf("Register exposures", "Camera response", "Merge HDR", "Write HDR master", "Generate preview")
    private var project by mutableStateOf<File?>(null)
    private var completed by mutableIntStateOf(0)
    private var busy by mutableStateOf(false)
    private var status by mutableStateOf("Import 2–16 compatible exposure-bracketed JPEG or PNG photos.")
    private var fraction by mutableFloatStateOf(0f)
    private var srgb by mutableStateOf(false)
    private val cancelled = AtomicBoolean(false)
    private var exportFile: File? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val saved = getPreferences(MODE_PRIVATE).getString("current", null)
        if (saved != null) {
            val root = File(filesDir, saved)
            val n = Native.completed(root.absolutePath)
            if (n >= 0) { project = root; completed = n; status = "Saved project restored." }
        }
        setContent { MaterialTheme { Surface(modifier = Modifier.fillMaxSize()) { Studio() } } }
    }

    private fun job(message: String, task: () -> Unit) {
        if (busy) return
        busy = true; cancelled.set(false); fraction = 0f; status = message
        thread(name = "hdrer-worker") {
            try { task() }
            catch (e: Exception) { runOnUiThread { status = e.message ?: "Processing failed." } }
            finally { Native.callback = null; runOnUiThread { busy = false } }
        }
    }

    private fun importPhotos(uris: List<Uri>) {
        if (uris.size !in 2..16) { status = "Select 2–16 photos."; return }
        val method = if (srgb) 1 else 0
        job("Importing original files…") {
            val staging = File(cacheDir, "import-" + UUID.randomUUID()).apply { mkdirs() }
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
                    file.absolutePath
                }
                val root = File(filesDir, "project-" + UUID.randomUUID())
                val result = Native.create(root.absolutePath, paths.toTypedArray(), method)
                check(result == 0) { "Import rejected ($result). Check JPEG/PNG, EXIF shutter/aperture/ISO, camera compatibility and orientation." }
                getPreferences(MODE_PRIVATE).edit().putString("current", root.name).apply()
                runOnUiThread { project = root; completed = 0; status = "Project saved. Run registration first." }
            } finally { staging.deleteRecursively() }
        }
    }

    private fun runStages(all: Boolean, reset: Int? = null) {
        val root = project ?: return
        val initial = reset ?: completed
        job("Processing…") {
            if (reset != null) {
                check(Native.reset(root.absolutePath, reset) == 0) { "Could not reset stage." }
                runOnUiThread { completed = reset }
            }
            for (stage in initial until (if (all) labels.size else initial + 1)) {
                if (cancelled.get()) break
                runOnUiThread { status = labels[stage]; fraction = 0f }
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
                runOnUiThread { completed = stage + 1; fraction = 1f; status = "${labels[stage]} saved." }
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
        Column(Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("HDRer", style = MaterialTheme.typography.headlineLarge)
            Text("Offline single-angle HDR · development build", style = MaterialTheme.typography.bodyMedium)
            Card { Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Camera response for new projects")
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Switch(checked = srgb, onCheckedChange = { srgb = it }, enabled = !busy)
                    Spacer(Modifier.width(8.dp)); Text(if (srgb) "Standard inverse sRGB" else "Calibrated Debevec")
                }
                Button(onClick = { picker.launch(arrayOf("image/jpeg", "image/png")) }, enabled = !busy) { Text("Import bracket photos") }
                Text("New imports create a separate project. Previously saved files are not overwritten.")
            } }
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
                    exportFile = File(project, "master/panorama.hdr"); exporter.launch("panorama.hdr")
                }) { Text("Export HDR master") }
                if (completed >= 5) {
                    val thumbnail = remember(project, completed, busy) {
                        BitmapFactory.decodeFile(File(project, "preview/thumbnail.png").absolutePath)?.asImageBitmap()
                    }
                    thumbnail?.let { Image(it, contentDescription = "Tone-mapped HDR preview",
                        modifier = Modifier.fillMaxWidth().heightIn(max = 420.dp), contentScale = ContentScale.Fit) }
                }
                if (completed >= 5) OutlinedButton(enabled = !busy, onClick = {
                    exportFile = File(project, "preview/preview.png"); exporter.launch("preview.png")
                }) { Text("Export PNG preview") }
            }
            Text("Keep the app open during processing. Completed stages survive an interruption. Panorama stitching and RAW imports are not available in this prototype.",
                style = MaterialTheme.typography.bodySmall)
        }
        confirmReset?.let { stage ->
            AlertDialog(onDismissRequest = { confirmReset = null }, title = { Text("Rerun ${labels[stage]}?") },
                text = { Text("This replaces this stage and later generated files. Export anything you want to keep first. Original photos are retained.") },
                confirmButton = { TextButton(onClick = { confirmReset = null; runStages(false, stage) }) { Text("Rerun") } },
                dismissButton = { TextButton(onClick = { confirmReset = null }) { Text("Cancel") } })
        }
    }
}
