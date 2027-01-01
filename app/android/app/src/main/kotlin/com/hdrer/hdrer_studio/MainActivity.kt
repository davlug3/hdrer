package com.hdrer.hdrer_studio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.camera2.*
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.params.ColorSpaceTransform
import android.hardware.camera2.params.MeteringRectangle
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.Image
import android.media.ImageReader
import android.os.*
import android.util.Size
import android.view.*
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.*
import io.flutter.plugin.platform.*
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private const val CAMERA = "hdrer/pro-camera"
private const val VIDEO = "hdrer/pro-video"

/**
 * JNI bridge to the portable DNG writer in libhdrer_core.so. Both buffers must
 * be direct; the wire format is documented in core/include/hdrer/dng.h.
 */
private object NativeDng {
    private val loadError: String? = try {
        System.loadLibrary("hdrer_core")
        null
    } catch (e: Throwable) {
        e.message ?: e.javaClass.simpleName
    }
    @JvmStatic external fun nativeWriteDng(
        raw: ByteBuffer, rawLength: Int,
        wire: ByteBuffer, wireLength: Int,
        path: String
    ): Int
    fun write(raw: ByteBuffer, rawLength: Int, wire: ByteBuffer, wireLength: Int, path: String): Int {
        loadError?.let { throw IllegalStateException("Native DNG writer unavailable: $it") }
        return nativeWriteDng(raw, rawLength, wire, wireLength, path)
    }
}

/** One tightly packed RAW16 frame copied out of the camera Image. */
private class RawSlot(val capacity: Int) {
    val buffer: ByteBuffer = ByteBuffer.allocateDirect(capacity).order(ByteOrder.LITTLE_ENDIAN)
    var width = 0
    var height = 0
}

/**
 * Bounded timestamp-paired frame ring used by the zero-shutter-lag capture
 * path. The oldest entry is evicted on overflow and returned to the caller so
 * its preallocated RAW slot can be recycled; drop accounting never blocks the
 * camera callback.
 */
internal class ZslRing<T>(val capacity: Int) {
    init { require(capacity > 0) { "ZslRing capacity must be positive." } }
    private val order = ArrayDeque<Long>()
    private val values = HashMap<Long, T>()
    var evicted = 0L
        private set
    val size: Int get() = synchronized(this) { values.size }
    fun contains(timestamp: Long): Boolean = synchronized(this) { values.containsKey(timestamp) }
    /** Inserts and returns the evicted oldest value, or null when none was evicted. */
    fun put(timestamp: Long, value: T): T? = synchronized(this) {
        require(!values.containsKey(timestamp)) { "Duplicate capture timestamp $timestamp." }
        var dropped: T? = null
        while (values.size >= capacity) {
            val oldest = order.removeFirst()
            dropped = values.remove(oldest)
            evicted++
        }
        order.addLast(timestamp)
        values[timestamp] = value
        dropped
    }
    fun remove(timestamp: Long): T? = synchronized(this) {
        val value = values.remove(timestamp) ?: return null
        order.remove(timestamp)
        value
    }
    fun removeIf(timestamp: Long, value: T): Boolean = synchronized(this) {
        if (values[timestamp] !== value) return false
        values.remove(timestamp)
        order.remove(timestamp)
        true
    }
    fun clear(): List<T> = synchronized(this) {
        val all = values.values.toList()
        order.clear()
        values.clear()
        all
    }
}

/** One captured frame owned by the I/O writer; raw or jpeg bytes are exclusive. */
private class FrameCapture(
    val timestamp: Long,
    val raw: RawSlot?,
    val jpeg: ByteArray?,
    val width: Int,
    val height: Int
)

private const val DNG_WIRE_HEADER = 432
private const val DNG_WIRE_MAGIC = 0x31474E44

/** JSONObject.put drops the key for null; keep explicit JSON nulls in our schema. */
private fun JSONObject.putNullable(name: String, value: Any?): JSONObject =
    put(name, value ?: JSONObject.NULL)

/** Build the pointer-free metadata wire buffer for hdrer_dng_write_wire. */
private fun buildDngWire(
    frame: FrameCapture,
    info: CameraCharacteristics,
    result: CaptureResult,
    orientationValue: Int
): ByteBuffer {
    val header = ByteBuffer.allocate(DNG_WIRE_HEADER).order(ByteOrder.LITTLE_ENDIAN)
    val blobs = java.io.ByteArrayOutputStream()
    fun offset(): Int = DNG_WIRE_HEADER + blobs.size()
    fun putBlob(bytes: ByteArray): Pair<Int, Int> {
        if (bytes.isEmpty()) return 0 to 0
        val off = offset()
        blobs.write(bytes)
        return off to bytes.size
    }
    fun putString(s: String?): Pair<Int, Int> = putBlob(s?.toByteArray(Charsets.UTF_8) ?: ByteArray(0))
    fun putStringField(offField: Int, s: String?) {
        val (off, len) = putString(s)
        header.putInt(offField, off)
        header.putInt(offField + 4, len)
    }

    val cfaEnum = info.get(CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT)
        ?: throw IllegalStateException("Camera does not report a RAW color filter arrangement.")
    val sensorCfa = when (cfaEnum) {
        CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT_RGGB -> byteArrayOf(0, 1, 1, 2)
        CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT_GRBG -> byteArrayOf(1, 0, 2, 1)
        CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT_GBRG -> byteArrayOf(1, 2, 0, 1)
        CameraCharacteristics.SENSOR_INFO_COLOR_FILTER_ARRANGEMENT_BGGR -> byteArrayOf(2, 1, 1, 0)
        else -> throw IllegalStateException(
            "Unsupported RAW color filter arrangement $cfaEnum; only Bayer RAW works with the portable CFA DNG.")
    }
    val width = frame.width
    val height = frame.height
    val pixelArray = info.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)
        ?: throw IllegalStateException("Pixel array size unavailable.")
    // Raw buffers are defined relative to the pre-correction active array;
    // raw metadata (shading maps, distortion fields) uses its top-left as (0,0).
    val preCorrection = info.get(CameraCharacteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE)
        ?: info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        ?: throw IllegalStateException("Pre-correction active array size unavailable.")
    val matchesPixelArray = pixelArray.width == width && pixelArray.height == height
    val matchesPreCorrection = preCorrection.width() == width &&
        preCorrection.height() == height
    if (!matchesPixelArray && !matchesPreCorrection) {
        throw IllegalStateException(
            "RAW buffer ${width}x$height matches neither pixel array ${pixelArray.width}x${pixelArray.height} " +
                "nor pre-correction active array ${preCorrection.width()}x${preCorrection.height()}.")
    }
    val activeTop: Int
    val activeLeft: Int
    val activeBottom: Int
    val activeRight: Int
    if (matchesPreCorrection) {
        activeTop = 0
        activeLeft = 0
        activeBottom = height
        activeRight = width
    } else {
        activeTop = preCorrection.top
        activeLeft = preCorrection.left
        activeBottom = preCorrection.bottom
        activeRight = preCorrection.right
    }
    if (activeLeft < 0 || activeTop < 0 || activeRight > width ||
        activeBottom > height || activeLeft >= activeRight || activeTop >= activeBottom) {
        throw IllegalStateException(
            "Pre-correction active area [$activeTop,$activeLeft,$activeBottom,$activeRight] " +
                "is invalid for RAW buffer ${width}x$height.")
    }
    // The CFA enum describes the top-left of the pixel array. A buffer that
    // contains only the pre-correction active array starts at (left, top), so
    // rotate the 2x2 phase when that offset is odd.
    val cfa: ByteArray
    if (matchesPixelArray) {
        cfa = sensorCfa
    } else {
        val dx = activeLeft and 1
        val dy = activeTop and 1
        cfa = ByteArray(4)
        for (y in 0 until 2) for (x in 0 until 2) {
            cfa[y * 2 + x] = sensorCfa[((y + dy) and 1) * 2 + ((x + dx) and 1)]
        }
    }
    val white = info.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL)
        ?: throw IllegalStateException("Sensor white level unavailable.")
    val dynamicBlack = result.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)
    val staticBlack = info.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)
    val black = FloatArray(4) { i ->
        when {
            dynamicBlack != null && dynamicBlack.size >= 4 -> dynamicBlack[i]
            staticBlack != null -> staticBlack.getOffsetForIndex(i % 2, i / 2).toFloat()
            else -> 0f
        }
    }
    val whiteLevels = FloatArray(4) { white.toFloat() }

    fun rationalMatrix(key: CameraCharacteristics.Key<ColorSpaceTransform>): FloatArray? {
        val value = info.get(key) ?: return null
        val out = FloatArray(9)
        for (row in 0 until 3) for (col in 0 until 3) {
            val r = value.getElement(col, row)
            if (r.denominator == 0) return null
            out[row * 3 + col] = r.numerator.toFloat() / r.denominator.toFloat()
        }
        return out
    }
    val color1 = rationalMatrix(CameraCharacteristics.SENSOR_COLOR_TRANSFORM1)
    val color2 = rationalMatrix(CameraCharacteristics.SENSOR_COLOR_TRANSFORM2)
    val cal1 = rationalMatrix(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM1)
    val cal2 = rationalMatrix(CameraCharacteristics.SENSOR_CALIBRATION_TRANSFORM2)
    val fwd1 = rationalMatrix(CameraCharacteristics.SENSOR_FORWARD_MATRIX1)
    val fwd2 = rationalMatrix(CameraCharacteristics.SENSOR_FORWARD_MATRIX2)
    val illum1 = (info.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT1)?.toInt() ?: 0) and 0xff
    val illum2 = (info.get(CameraCharacteristics.SENSOR_REFERENCE_ILLUMINANT2)?.toInt() ?: 0) and 0xff
    val neutral = FloatArray(3)
    result.get(CaptureResult.SENSOR_NEUTRAL_COLOR_POINT)?.takeIf { it.size >= 3 }?.let { points ->
        for (i in 0 until 3) {
            val r = points[i]
            if (r.denominator != 0) neutral[i] = r.numerator.toFloat() / r.denominator.toFloat()
        }
    }
    val noise = result.get(CaptureResult.SENSOR_NOISE_PROFILE)
    val noiseOut = DoubleArray(6)
    var noiseCount = 0
    if (noise != null && noise.size == 1) {
        val s = noise[0].first
        val o = noise[0].second
        if (s.isFinite() && s > 0.0 && o.isFinite() && o >= 0.0) {
            noiseOut[0] = s; noiseOut[1] = o
            noiseCount = 2
        }
    } else if (noise != null && noise.size == 4) {
        // Android orders 4 channel pairs in CFA top-left order. DNG expects
        // R,G,B planes; for each plane keep the channel with the larger shot
        // noise coefficient (same rule as Camera2 DngCreator).
        var valid = true
        for (plane in 0 until 3) {
            var bestS = 0.0
            var bestO = 0.0
            var found = false
            for (c in 0 until 4) {
                if (cfa[c].toInt() == plane) {
                    val s = noise[c].first
                    val o = noise[c].second
                    if (!s.isFinite() || !o.isFinite() || s <= 0.0 || o < 0.0) { valid = false; break }
                    if (s > bestS) { bestS = s; bestO = o; found = true }
                }
            }
            if (!valid || !found) { valid = false; break }
            noiseOut[plane * 2] = bestS
            noiseOut[plane * 2 + 1] = bestO
        }
        if (valid) noiseCount = 6
    }
    val exposureNs = result.get(CaptureResult.SENSOR_EXPOSURE_TIME)
    val iso = result.get(CaptureResult.SENSOR_SENSITIVITY)
    val aperture = result.get(CaptureResult.LENS_APERTURE)
        ?: info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.firstOrNull()
    val focal = result.get(CaptureResult.LENS_FOCAL_LENGTH)
        ?: info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
    val boost = result.get(CaptureResult.CONTROL_POST_RAW_SENSITIVITY_BOOST)
    val baseline = if (boost != null && boost > 0) ln(boost / 100.0).toFloat() / ln(2.0).toFloat() else Float.NaN
    val timestampNs = result.get(CaptureResult.SENSOR_TIMESTAMP)
    val nowEpochMs = if (timestampNs != null)
        System.currentTimeMillis() - (SystemClock.elapsedRealtimeNanos() - timestampNs) / 1_000_000L
    else System.currentTimeMillis()
    val dateFormat = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).apply { timeZone = TimeZone.getDefault() }
    val datetime = dateFormat.format(Date(nowEpochMs))

    header.putInt(0, DNG_WIRE_MAGIC)
    header.putInt(4, 1)
    header.putInt(8, width)
    header.putInt(12, height)
    header.putInt(16, activeTop)
    header.putInt(20, activeLeft)
    header.putInt(24, activeBottom)
    header.putInt(28, activeRight)
    header.putInt(32, orientationValue)
    header.putInt(36, illum1)
    header.putInt(40, illum2)
    header.putInt(44, noiseCount)
    header.putFloat(48, (exposureNs ?: -1L).toFloat() / 1_000_000_000f)
    header.putFloat(52, (iso ?: -1).toFloat())
    header.putFloat(56, aperture ?: -1f)
    header.putFloat(60, focal ?: -1f)
    header.putFloat(64, baseline)
    // Reserve offsets 68..112 (opcodes, strings) after blobs are built.
    for (i in 0 until 4) header.put(116 + i, cfa[i])
    for (i in 0 until 4) header.putFloat(120 + 4 * i, black[i])
    for (i in 0 until 4) header.putFloat(136 + 4 * i, whiteLevels[i])
    fun putMatrix(base: Int, m: FloatArray?) {
        for (i in 0 until 9) header.putFloat(base + 4 * i, m?.get(i) ?: 0f)
    }
    putMatrix(152, color1)
    putMatrix(188, cal1)
    putMatrix(224, fwd1)
    putMatrix(260, color2)
    putMatrix(296, cal2)
    putMatrix(332, fwd2)
    for (i in 0 until 3) header.putFloat(368 + 4 * i, neutral[i])
    for (i in 0 until 6) header.putDouble(380 + 8 * i, noiseOut[i])
    val make = Build.MANUFACTURER ?: "Unknown"
    val model = Build.MODEL ?: "Android camera"
    val (makeOff, makeLen) = putString(make)
    val (modelOff, modelLen) = putString(model)
    val (swOff, swLen) = putString("HDRer Studio")
    val (dateOff, dateLen) = putString(datetime)
    header.putInt(84, makeOff); header.putInt(88, makeLen)
    header.putInt(92, modelOff); header.putInt(96, modelLen)
    header.putInt(100, swOff); header.putInt(104, swLen)
    header.putInt(108, dateOff); header.putInt(112, dateLen)
    header.putInt(68, 0); header.putInt(72, 0)
    header.putInt(76, 0); header.putInt(80, 0)
    val payload = blobs.toByteArray()
    val wire = ByteBuffer.allocateDirect(DNG_WIRE_HEADER + payload.size)
        .order(ByteOrder.LITTLE_ENDIAN)
    wire.put(header.array())
    wire.put(payload)
    wire.flip()
    return wire
}

/** Process-wide Kotlin crash + breadcrumb logger (filesDir/diagnostics).
 * Mirrors the Dart DiagnosticLog line format so logs merge by timestamp.
 * Storage failures are swallowed: logging must never crash the app. */
private object CrashLog {
    @Volatile private var dir: java.io.File? = null
    @Volatile private var installed = false

    fun init(context: Context) {
        if (installed) return
        installed = true
        try {
            val d = java.io.File(context.filesDir, "diagnostics").apply { mkdirs() }
            dir = d
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                try {
                    val sb = StringBuilder()
                    sb.append("${java.time.Instant.now()} [kotlin-crash] thread=${thread.name} $error\n")
                    var cause: Throwable? = error
                    while (cause != null) {
                        sb.append(cause.stackTraceToString()).append('\n')
                        cause = cause.cause
                    }
                    val f = java.io.File(d, "kotlin-crash.log")
                    f.appendText(sb.toString())
                    java.io.FileOutputStream(f, true).use { it.fd.sync() }
                } catch (_: Throwable) {
                }
                if (previous != null) previous.uncaughtException(thread, error)
                else {
                    android.os.Process.killProcess(android.os.Process.myPid())
                    kotlin.system.exitProcess(10)
                }
            }
            event("kotlin", "crash handler installed")
        } catch (_: Throwable) {
        }
    }

    fun event(area: String, message: String) {
        try {
            val d = dir ?: return
            val clean = message.replace('\n', ' ').replace('\r', ' ')
            java.io.File(d, "kotlin.log").appendText(
                "${java.time.Instant.now()} [$area] $clean\n")
        } catch (_: Throwable) {
        }
    }
}

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        CrashLog.init(this)
        super.onCreate(savedInstanceState)
    }
    private var permission: ((Boolean) -> Unit)? = null
    fun authorize(callback: (Boolean) -> Unit) = authorizePermission(Manifest.permission.CAMERA, callback)
    fun authorizeAudio(callback: (Boolean) -> Unit) = authorizePermission(Manifest.permission.RECORD_AUDIO, callback)
    private fun authorizePermission(name: String, callback: (Boolean) -> Unit) {
        if (checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED)
            return callback(true)
        if (permission != null) return callback(false)
        permission = callback
        requestPermissions(arrayOf(name), 7142)
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, names, grants)
        if (code == 7142) {
            val answer = permission
            permission = null
            answer?.invoke(grants.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        RenderBackground.engineForActivity()

    override fun shouldDestroyEngineWithHost(): Boolean =
        !RenderBackground.retains(flutterEngine)

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        RenderBackground.detach(this, flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val firstAttachment = RenderBackground.attach(this, flutterEngine)
        val app = applicationContext
        RenderBackground.install(app, flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hdrer/diagnostics").setMethodCallHandler { call, reply ->
            if (call.method == "simulateCrash") {
                throw RuntimeException("Simulated crash requested from Diagnostics (debug)")
            }
            if (call.method != "previousExit") { reply.notImplemented(); return@setMethodCallHandler }
            try {
                val am = app.getSystemService(android.app.ActivityManager::class.java)
                val exit = if (Build.VERSION.SDK_INT >= 30)
                    am?.getHistoricalProcessExitReasons(app.packageName, 0, 1)?.firstOrNull()
                else null
                reply.success(if (Build.VERSION.SDK_INT >= 30 && exit != null) mapOf(
                    "timestamp" to exit.timestamp,
                    "reason" to exit.reason,
                    "status" to exit.status,
                    "pssKiB" to exit.pss,
                    "rssKiB" to exit.rss,
                    "importance" to exit.importance
                ) else null)
            } catch (e: Exception) { reply.error("diagnostics", e.message, null) }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hdrer/resources").setMethodCallHandler { call, reply ->
            if (call.method != "sample") { reply.notImplemented(); return@setMethodCallHandler }
            try {
                val mem = android.app.ActivityManager.MemoryInfo()
                val am = app.getSystemService(android.app.ActivityManager::class.java)
                am?.getMemoryInfo(mem)
                val metrics = mutableMapOf<String,Any>(
                    "cpuMs" to android.os.Process.getElapsedCpuTime(),
                    "freeBytes" to app.filesDir.usableSpace,
                    "totalBytes" to app.filesDir.totalSpace
                )
                if (am != null) {
                    metrics["totalRam"] = mem.totalMem
                    metrics["availableRam"] = mem.availMem
                }
                metrics["nativeHeapBytes"] = Debug.getNativeHeapAllocatedSize()
                metrics["lowMemory"] = mem.lowMemory
                metrics.putAll(readGpuStats())
                reply.success(metrics)
            } catch (e: Exception) { reply.error("resources", e.message, null) }
        }
        if (!firstAttachment) return
        flutterEngine.platformViewsController.registry.registerViewFactory(CAMERA,
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView =
                    RawCamera(RenderBackground.currentActivity(), context,
                        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "$CAMERA/$id"))
            })
        flutterEngine.platformViewsController.registry.registerViewFactory(VIDEO,
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView =
                    VideoCamera(RenderBackground.currentActivity(), context,
                        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "$VIDEO/$id"))
            })
        flutterEngine.platformViewsController.registry.registerViewFactory("hdrer/video-review",
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView =
                    VideoReviewView(context, MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hdrer/video-review/$id"))
            })
    }

}

/** Read GPU utilization from sysfs. Tries Qualcomm KGSL paths first, then generic devfreq. */
private fun readGpuStats(): Map<String, Any> {
    val result = mutableMapOf<String, Any>()
    // Qualcomm KGSL: read gpu_busy_percentage directly
    val kgslBusyPaths = listOf(
        "/sys/class/kgsl/kgsl-3d0/gpu_busy_percentage",
        "/sys/class/kgsl/kgsl-3d0/devfreq/gpu_busy_percentage"
    )
    for (path in kgslBusyPaths) {
        val busy = readSysfsInt(path)
        if (busy != null) {
            result["gpuBusyPercent"] = busy
            break
        }
    }
    // If no busy % found, try devfreq cur/max frequency ratio
    if (!result.containsKey("gpuBusyPercent")) {
        val devfreqDirs = listOf(
            "/sys/class/devfreq",
            "/sys/class/kgsl/kgsl-3d0/devfreq"
        )
        for (dirPath in devfreqDirs) {
            val dir = java.io.File(dirPath)
            val files = dir.listFiles() ?: continue
            for (child in files) {
                val cur = readSysfsLong("${child.path}/cur_freq")
                val max = readSysfsLong("${child.path}/max_freq")
                if (cur != null && max != null && max > 0) {
                    result["gpuBusyPercent"] = ((cur.toDouble() / max) * 100).toInt()
                    break
                }
            }
            if (result.containsKey("gpuBusyPercent")) break
        }
    }
    return result
}

private fun readSysfsInt(path: String): Int? {
    return readSysfsLong(path)?.toInt()
}

private fun readSysfsLong(path: String): Long? {
    return try {
        java.io.File(path).readText().trim().toLongOrNull()
    } catch (_: Exception) {
        null
    }
}

@Suppress("DEPRECATION")
private class RawCamera(val activity: MainActivity, context: Context, val channel: MethodChannel) :
    PlatformView, TextureView.SurfaceTextureListener {
    private val view = TextureView(context)
    private val scopeSampler = PreviewScopeSampler(view)
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("HDRer RAW").apply { start() }
    private val worker = Handler(thread.looper)
    private val manager = requireNotNull(context.getSystemService(CameraManager::class.java))
    private lateinit var info: CameraCharacteristics
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var analysisReader: ImageReader? = null
    private var analysisEnabled = false
    private var analysisW = 0
    private var analysisH = 0
    @Volatile private var analysisMeanLuma = 0.0
    @Volatile private var analysisHistogram = IntArray(16)
    private var surface: Surface? = null
    private var pending: MethodChannel.Result? = null
    private val ioThread = HandlerThread("HDRer capture I/O", android.os.Process.THREAD_PRIORITY_BACKGROUND).apply { start() }
    private val io = Handler(ioThread.looper)
    // Both callbacks and all cross-map transitions run on worker. Frames are
    // copied out of the camera Image and the Image is closed before a detached
    // FrameCapture is handed to io. Tags preserve request order. Only one
    // bracket can own the reader until all its writes have completed.
    private val maxFrames = 7
    private var burst = false
    private var bracketEv = emptyList<Double>()
    private val paired = mutableSetOf<Int>()
    private val timestamps = mutableSetOf<Long>()
    private val frames = ZslRing<FrameCapture>(maxFrames + 4)
    private val results = ConcurrentHashMap<Long, CaptureResult>()
    private var waiting = false
    private var shot = 0L
    private var rawWidth = 0
    private var rawHeight = 0
    private val maxSlots = maxFrames + 4
    private val slotLock = Any()
    private val rawPool = ArrayDeque<RawSlot>()
    private var allocatedSlots = 0
    private val latencyLock = Any()
    private val latencyRing = LongArray(128)
    private var latencyCount = 0L
    private var latencyNext = 0
    private var latencyMax = 0L
    @Volatile private var droppedFrames = 0L
    @Volatile private var captureBufferLost = 0L
    @Volatile private var lastAcquireToCloseNs = 0L

    private val sensorManager = context.getSystemService(SensorManager::class.java)
    private val gyroSensor = sensorManager?.getDefaultSensor(Sensor.TYPE_GYROSCOPE)
    private val gyroThread = HandlerThread("HDRer gyro").apply { start() }
    private val gyroHandler = Handler(gyroThread.looper)
    private val gyroLock = Any()
    private val gyroTimes = LongArray(4096)
    private val gyroValues = FloatArray(4096 * 3)
    private var gyroHead = 0
    private var gyroSize = 0
    private var gyroListening = false
    private val gyroListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent) {
            if (event.sensor.type != Sensor.TYPE_GYROSCOPE || event.values.size < 3) return
            synchronized(gyroLock) {
                gyroTimes[gyroHead] = event.timestamp
                gyroValues[gyroHead * 3] = event.values[0]
                gyroValues[gyroHead * 3 + 1] = event.values[1]
                gyroValues[gyroHead * 3 + 2] = event.values[2]
                gyroHead = (gyroHead + 1) % gyroTimes.size
                if (gyroSize < gyroTimes.size) gyroSize++
            }
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    private fun startGyro() {
        if (gyroListening || gyroSensor == null) return
        gyroListening = true
        runCatching {
            sensorManager?.registerListener(gyroListener, gyroSensor,
                SensorManager.SENSOR_DELAY_FASTEST, gyroHandler)
        }
    }

    private fun stopGyro() {
        if (!gyroListening) return
        gyroListening = false
        runCatching { sensorManager?.unregisterListener(gyroListener) }
    }

    private fun gyroWindow(startNs: Long, endNs: Long): JSONObject {
        val record = JSONObject()
            .put("available", gyroSensor != null && gyroListening)
            .put("windowStartNs", startNs)
            .put("windowEndNs", endNs)
        if (gyroSensor == null) return record.put("samples", JSONArray())
        val samples = JSONArray()
        synchronized(gyroLock) {
            if (gyroSize > 0) {
                val capacity = gyroTimes.size
                val oldest = (gyroHead - gyroSize + capacity) % capacity
                for (i in 0 until gyroSize) {
                    val idx = (oldest + i) % capacity
                    val t = gyroTimes[idx]
                    if (t in startNs..endNs) {
                        if (samples.length() >= 512) break
                        samples.put(JSONArray().put(t)
                            .put(gyroValues[idx * 3].toDouble())
                            .put(gyroValues[idx * 3 + 1].toDouble())
                            .put(gyroValues[idx * 3 + 2].toDouble()))
                    }
                }
            }
        }
        return record.put("samples", samples)
    }

    private fun latestGyroNs(): Long = synchronized(gyroLock) {
        if (gyroSize == 0) SystemClock.elapsedRealtimeNanos()
        else gyroTimes[(gyroHead - 1 + gyroTimes.size) % gyroTimes.size]
    }

    private fun gyroPose(): Map<String, Any> {
        if (gyroSensor == null) return mapOf(
            "available" to false, "yawDeg" to 0.0, "pitchDeg" to 0.0, "rollDeg" to 0.0)
        var qw = 1.0; var qx = 0.0; var qy = 0.0; var qz = 0.0
        val zero = gyroZeroNs
        synchronized(gyroLock) {
            if (gyroSize > 0 && zero >= 0) {
                val capacity = gyroTimes.size
                val oldest = (gyroHead - gyroSize + capacity) % capacity
                var prev = zero
                for (i in 0 until gyroSize) {
                    val idx = (oldest + i) % capacity
                    val t = gyroTimes[idx]
                    if (t < zero) continue
                    val dt = (t - prev).coerceIn(0L, 100_000_000L) / 1e9
                    prev = t
                    if (dt <= 0.0) continue
                    val wx = gyroValues[idx * 3].toDouble()
                    val wy = gyroValues[idx * 3 + 1].toDouble()
                    val wz = gyroValues[idx * 3 + 2].toDouble()
                    val norm = kotlin.math.sqrt(wx * wx + wy * wy + wz * wz)
                    if (norm < 1e-12) continue
                    val half = norm * dt / 2.0
                    val scale = kotlin.math.sin(half) / norm
                    val dx = wx * scale; val dy = wy * scale; val dz = wz * scale
                    val dw = kotlin.math.cos(half)
                    val nqx = qw * dx + qx * dw + qy * dz - qz * dy
                    val nqy = qw * dy - qx * dz + qy * dw + qz * dx
                    val nqz = qw * dz + qx * dy - qy * dx + qz * dw
                    val nqw = qw * dw - qx * dx - qy * dy - qz * dz
                    val len = kotlin.math.sqrt(nqw * nqw + nqx * nqx + nqy * nqy + nqz * nqz)
                    if (len < 1e-12) continue
                    qw = nqw / len; qx = nqx / len; qy = nqy / len; qz = nqz / len
                }
            }
        }
        val yaw = kotlin.math.atan2(2.0 * (qw * qz + qx * qy), 1.0 - 2.0 * (qy * qy + qz * qz))
        val pitch = kotlin.math.asin((2.0 * (qw * qy - qz * qx)).coerceIn(-1.0, 1.0))
        val roll = kotlin.math.atan2(2.0 * (qw * qx + qy * qz), 1.0 - 2.0 * (qx * qx + qy * qy))
        val rad2deg = 180.0 / Math.PI
        return mapOf(
            "available" to true,
            "yawDeg" to yaw * rad2deg,
            "pitchDeg" to pitch * rad2deg,
            "rollDeg" to roll * rad2deg)
    }

    private val deadline = Runnable {
        if (!closed && pending != null) fail("Camera timed out waiting for a capture or its matching metadata.")
    }

    private fun armTimeout(exposureNs: Long) {
        worker.removeCallbacks(deadline)
        worker.postDelayed(deadline, 15000L + exposureNs / 1000000L)
    }

    private fun recordLatency(ns: Long) {
        lastAcquireToCloseNs = ns
        synchronized(latencyLock) {
            latencyRing[latencyNext] = ns
            latencyNext = (latencyNext + 1) % latencyRing.size
            if (latencyCount < latencyRing.size) latencyCount++
            if (ns > latencyMax) latencyMax = ns
        }
    }

    private fun latencyStats(): Map<String, Any> {
        synchronized(latencyLock) {
            if (latencyCount == 0L) return mapOf(
                "count" to 0, "p50Ns" to 0L, "p95Ns" to 0L, "maxNs" to 0L, "lastNs" to 0L)
            val n = latencyCount.toInt()
            val sorted = LongArray(n)
            for (i in 0 until n) sorted[i] = latencyRing[(latencyNext - n + i + latencyRing.size) % latencyRing.size]
            sorted.sort()
            return mapOf(
                "count" to latencyCount,
                "p50Ns" to sorted[((n - 1) * 50) / 100],
                "p95Ns" to sorted[((n - 1) * 95) / 100],
                "maxNs" to latencyMax,
                "lastNs" to sorted[n - 1])
        }
    }

    private fun captureStats(): Map<String, Any> = mapOf(
        "droppedFrames" to droppedFrames,
        "captureBufferLost" to captureBufferLost,
        "rawSlotCapacity" to maxSlots,
        "zslRingCapacity" to maxFrames + 4,
        "zslRingEvicted" to frames.evicted,
        "rawSlotsAllocated" to synchronized(slotLock) { allocatedSlots },
        "acquireToCloseNs" to latencyStats(),
        "gyroAvailable" to (gyroSensor != null),
        "gyroListening" to gyroListening)

    private fun borrowRawSlot(): RawSlot? = synchronized(slotLock) {
        if (rawPool.isNotEmpty()) return rawPool.removeLast()
        if (allocatedSlots >= maxSlots || rawWidth <= 0 || rawHeight <= 0) return null
        try {
            val slot = RawSlot(rawWidth * rawHeight * 2)
            allocatedSlots++
            slot
        } catch (_: OutOfMemoryError) {
            null
        }
    }

    private fun releaseRawSlot(slot: RawSlot?) {
        if (slot == null) return
        synchronized(slotLock) { rawPool.addLast(slot) }
    }

    private fun releaseFrame(frame: FrameCapture?) {
        releaseRawSlot(frame?.raw)
    }

    /** Create the RAW/JPEG reader and attach the listener once on worker. */
    private fun createCaptureReader(size: Size): ImageReader {
        val buffers = if (captureFormat == ImageFormat.RAW_SENSOR) maxFrames + 4 else 4
        return ImageReader.newInstance(size.width, size.height, captureFormat, buffers).also {
            it.setOnImageAvailableListener({ source ->
                if (!closed) try {
                    onCameraImage(source)
                } catch (e: Exception) { fail(e.message ?: "Cannot acquire camera frame.") }
            }, worker)
        }
    }

    /** Detach and drain a reader on worker; close it only after all I/O exits. */
    private fun retireReader(old: ImageReader?) {
        if (old == null) return
        runCatching { old.setOnImageAvailableListener(null, null) }
        runCatching {
            while (true) {
                val image = old.acquireNextImage() ?: break
                image.close()
            }
        }
        io.post { runCatching { old.close() } }
    }

    /** Copy RAW16 rows into a tight direct buffer, honoring altitude strides/position. */
    private fun copyRawImage(image: Image, slot: RawSlot) {
        val plane = image.planes.firstOrNull()
            ?: throw IllegalStateException("RAW image has no plane.")
        val base = plane.buffer.position()
        val limit = plane.buffer.limit()
        val width = image.width
        val height = image.height
        val pixelStride = plane.pixelStride
        val rowStride = plane.rowStride
        if (pixelStride != 2) {
            throw IllegalStateException("Unsupported RAW pixel stride $pixelStride.")
        }
        if (width != rawWidth || height != rawHeight) {
            throw IllegalStateException(
                "RAW frame ${width}x$height differs from configured ${rawWidth}x$rawHeight.")
        }
        val rowBytes = width * 2
        val total = rowBytes * height
        if (total > slot.capacity) {
            throw IllegalStateException("RAW slot capacity ${slot.capacity} < $total.")
        }
        if (rowStride < rowBytes || base < 0 || (height - 1).toLong() * rowStride +
                base + rowBytes > limit) {
            throw IllegalStateException("RAW plane is too small for ${width}x$height.")
        }
        val dst = slot.buffer.duplicate()
        dst.clear()
        for (y in 0 until height) {
            val start = base + y * rowStride
            // Use a fresh duplicate per row so position/limit changes never conflict.
            val row = plane.buffer.duplicate()
            row.limit(limit)
            row.position(start)
            row.limit(start + rowBytes)
            dst.put(row)
        }
        slot.buffer.clear()
        slot.buffer.limit(total)
        slot.buffer.position(0)
        if (ByteOrder.nativeOrder() != ByteOrder.LITTLE_ENDIAN) {
            for (i in 0 until total step 2) {
                val a = slot.buffer.get(i)
                val b = slot.buffer.get(i + 1)
                slot.buffer.put(i, b)
                slot.buffer.put(i + 1, a)
            }
        }
        slot.width = width
        slot.height = height
    }

    /** Runs on worker. Copies and closes the Image before anything touches I/O. */
    private fun onCameraImage(source: ImageReader) {
        val image = try { source.acquireNextImage() } catch (_: IllegalStateException) { null } ?: return
        val startNs = System.nanoTime()
        var stored: FrameCapture? = null
        var keep = false
        try {
            if (closed || !waiting || pending == null) return
            val timestamp = image.timestamp
            if (timestamp in timestamps || frames.contains(timestamp)) return
            val capture: FrameCapture
            if (captureFormat == ImageFormat.RAW_SENSOR) {
                val slot = borrowRawSlot()
                if (slot == null) {
                    droppedFrames++
                    fail("RAW buffer pool exhausted while capturing. Please retry.")
                    return
                }
                try {
                    copyRawImage(image, slot)
                    capture = FrameCapture(timestamp, slot, null, image.width, image.height)
                } catch (t: Throwable) {
                    releaseRawSlot(slot)
                    throw t
                }
            } else {
                val plane = image.planes.firstOrNull()?.buffer
                    ?: throw IllegalStateException("JPEG image has no plane.")
                val copy = plane.duplicate()
                val bytes = ByteArray(copy.remaining())
                copy.get(bytes)
                capture = FrameCapture(timestamp, null, bytes, image.width, image.height)
            }
            CrashLog.event("camera", "image acquired ts=$timestamp")
            val evicted = frames.put(timestamp, capture)
            if (evicted != null) {
                droppedFrames++
                releaseFrame(evicted)
            }
            stored = capture
            keep = true
            match(timestamp)
        } catch (e: Exception) {
            fail(e.message ?: "Cannot acquire camera frame.")
        } finally {
            val pendingFrame = stored
            if (!keep && pendingFrame != null && frames.removeIf(pendingFrame.timestamp, pendingFrame)) {
                releaseFrame(pendingFrame)
            }
            runCatching { image.close() }
            recordLatency(System.nanoTime() - startNs)
        }
    }

    private fun clearPairs() {
        waiting = false
        worker.removeCallbacks(deadline)
        for (frame in frames.clear()) releaseFrame(frame)
        results.clear()
    }
    private var authorized = false
    private var selectedId: String? = null
    private var requestedPhysicalCameraId: String? = null
    private var activePhysicalCameraId: String? = null
    private var captureFormat = ImageFormat.RAW_SENSOR
    private var jpegQuality = 100.toByte()
    private var awbMode = CaptureRequest.CONTROL_AWB_MODE_AUTO
    private var awbLock = false
    private var aperture: Float? = null
    private var autoExposure = false
    private var exposureMode = "manual"
    private var meteringPattern = "matrix"
    private var afMode = "afc"
    @Volatile private var lastActualExposureNs: Long? = null
    @Volatile private var lastActualIso: Int? = null
    @Volatile private var lastAeState: Int? = null
    private var evIndex = 0
    private var sequenceIso = emptyList<Int>()
    private var sequenceFocus: List<Float>? = null
    private var zoom = 1f
    private var ois = false
    private fun maxZoom(): Float = if (captureFormat == ImageFormat.JPEG &&
        info.availableCaptureRequestKeys?.contains(CaptureRequest.SCALER_CROP_REGION) == true &&
        info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE) != null)
        maxOf(1f, info.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM) ?: 1f) else 1f
    private fun supportsOis(): Boolean = (info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION) ?: intArrayOf()).let {
        CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON in it && CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF in it
    } && info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE) == true &&
        info.availableCaptureResultKeys?.contains(CaptureResult.LENS_OPTICAL_STABILIZATION_MODE) == true
    private fun supportsRawBurst(): Boolean {
        val caps = info.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
        return captureFormat == ImageFormat.RAW_SENSOR &&
            CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW in caps &&
            CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in caps
    }

    private fun canDisableVideoStabilization(): Boolean =
        CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF in
            (info.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES) ?: intArrayOf()) &&
        info.availableCaptureRequestKeys?.contains(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE) == true

    private fun oisMatches(result: CaptureResult): Boolean {
        if (!supportsOis()) return true
        val actual = result.get(CaptureResult.LENS_OPTICAL_STABILIZATION_MODE)
        // Some devices omit mode metadata when stabilization is off.
        return if (ois) actual == CaptureResult.LENS_OPTICAL_STABILIZATION_MODE_ON
            else actual == null || actual == CaptureResult.LENS_OPTICAL_STABILIZATION_MODE_OFF
    }

    // Snap requested offsets to compensation indices, then use fixed ISO
    // and manual shutter times. AE cannot converge separately inside a burst.
    private fun planBurst(offsets: List<Double>): List<Long> {
        require(offsets.size in 2..maxFrames && offsets.all { it.isFinite() && it in -16.0..16.0 }) {
            "Invalid EV sequence."
        }
        val range = info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        val step = info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toDouble() ?: 0.0
        val limits = requireNotNull(info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE))
        val maximum = minOf(limits.upper, requireNotNull(info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)))
        bracketEv = offsets.map { ev ->
            if (range != null && range.upper > range.lower && step.isFinite() && step > 0.0)
                (ev / step).roundToInt().coerceIn(range.lower,range.upper) * step
            else ev // No compensation support. Manual exposure still has sensor limits.
        }
        val times = bracketEv.map { ev ->
            (shutter.toDouble() * 2.0.pow(ev)).roundToLong().coerceIn(limits.lower,maximum)
        }
        require(times.distinct().size == times.size) {
            "EV steps collapse to the same shutter time. Reduce spacing or change base exposure."
        }
        return times
    }

    private fun supportsFocusBracket(): Boolean = minFocus > 0f &&
        CaptureRequest.CONTROL_AF_MODE_OFF in (info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()) &&
        info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_FOCUS_DISTANCE) == true &&
        info.availableCaptureResultKeys?.contains(CaptureResult.LENS_FOCUS_DISTANCE) == true &&
        info.availableCaptureResultKeys?.contains(CaptureResult.LENS_STATE) == true
    private var torch = false
    private fun eligibleIds(): List<String> = manager.cameraIdList.filter { id ->
        val c = manager.getCameraCharacteristics(id)
        val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
        c.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK &&
        (captureFormat != ImageFormat.RAW_SENSOR || CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW in caps) &&
            CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in caps &&
            c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?.getOutputSizes(captureFormat)?.isNotEmpty() == true
    }
    private fun cameras(): List<Map<String, Any>> = eligibleIds().map { id ->
        val c = manager.getCameraCharacteristics(id)
        val facing = when (c.get(CameraCharacteristics.LENS_FACING)) {
            CameraCharacteristics.LENS_FACING_BACK -> "Rear"
            CameraCharacteristics.LENS_FACING_FRONT -> "Front"
            else -> "External"
        }
        val focal = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.joinToString("/") ?: "?"
        val sensor = c.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val pixels = c.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)
        val apertures = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.toList() ?: emptyList()
        val focusDistance = c.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
        val focalLengths = c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.toList() ?: emptyList()
        val physicalIds = if (Build.VERSION.SDK_INT >= 28) c.physicalCameraIds.sorted() else emptyList()
        val physicalModules = physicalIds.map { physicalId ->
            val physical = manager.getCameraCharacteristics(physicalId)
            val focalLengths = physical.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.toList() ?: emptyList()
            val apertures = physical.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.toList() ?: emptyList()
            val pixels = physical.get(CameraCharacteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE)
            val physicalCaps = physical.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
            val physicalKeys = physical.availableCaptureRequestKeys ?: emptyList()
            val supportsManualControls =
                CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in physicalCaps &&
                listOf(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.SENSOR_EXPOSURE_TIME,
                    CaptureRequest.SENSOR_SENSITIVITY, CaptureRequest.SENSOR_FRAME_DURATION,
                    CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AF_MODE)
                    .all { it in physicalKeys } &&
                physical.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                    ?.getOutputSizes(ImageFormat.JPEG)?.isNotEmpty() == true
            mapOf(
                "id" to physicalId,
                "label" to "Physical lens · ${focalLengths.joinToString("/")} mm · ${physicalId}",
                "focalLengthsMm" to focalLengths,
                "apertures" to apertures,
                "pixelWidth" to (pixels?.width ?: 0),
                "pixelHeight" to (pixels?.height ?: 0),
                "supportsManualControls" to supportsManualControls
            )
        }
        mapOf(
            "id" to id,
            "label" to "$facing · $focal mm · camera $id",
            "facing" to facing.lowercase(),
            "focalLengthsMm" to focalLengths,
            "apertures" to apertures,
            "sensorWidthMm" to (sensor?.width ?: 0f),
            "sensorHeightMm" to (sensor?.height ?: 0f),
            "pixelWidth" to (pixels?.width ?: 0),
            "pixelHeight" to (pixels?.height ?: 0),
            "minimumFocusDiopters" to focusDistance,
            "physicalCameraIds" to physicalIds,
            "physicalCameras" to physicalModules
        )
    }
    private fun validateExposure(gain: Int, time: Long) {
        val isos = info.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)!!
        val times = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!
        require(isos.contains(gain) && times.contains(time) &&
            time <= info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!) { "Exposure outside camera range." }
    }
    private var opening = false
    @Volatile private var closed = false
    private var previewW = 0
    private var previewH = 0
    private var orientation = 0
    private var sensorAngle = 0
    private var minFocus = 0f
    private var lens: Float? = null
    private var iso = 0
    private var focus: Float? = null
    @Volatile private var tapNorm: Pair<Float, Float>? = null
    @Volatile private var lastTapRect: Rect? = null
    @Volatile private var gyroZeroNs = -1L
    private var shutter = 0L
    private var sequence = emptyList<Long>()
    private val saved = sortedMapOf<Int, String>()
    private lateinit var folder: File

    override fun getView(): View = view
    override fun dispose() {
        channel.setMethodCallHandler(null)
        shutdown()
    }

    init {
        view.surfaceTextureListener = this
        view.setOnTouchListener { _, ev ->
            CrashLog.event("touch", "action=${ev.action} x=${ev.x.toInt()} y=${ev.y.toInt()}")
            false
        }
        channel.setMethodCallHandler { call, result ->
            CrashLog.event("channel", call.method)
            if (closed && call.method != "close") {
                result.error("closed", "Camera closed.", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "monitor" -> {
                    if (closed) result.error("closed", "Camera closed.", null)
                    else result.success(scopeSampler.read(call.argument<Boolean>("sample") == true) + mapOf(
                        "analysisStream" to mapOf(
                            "enabled" to analysisEnabled,
                            "width" to analysisW,
                            "height" to analysisH,
                            "meanLuma" to analysisMeanLuma,
                            "lumaHistogram" to analysisHistogram.toList()
                        ),
                        "capture" to captureStats()
                    ))
                }
                "aeSnapshot" -> {
                    worker.post {
                        if (closed || session == null || pending != null) {
                            result.error("camera", "Camera unavailable.", null)
                            return@post
                        }
                        val aeModes = info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf()
                        if (CaptureRequest.CONTROL_AE_MODE_ON !in aeModes) {
                            result.error("camera", "Auto-exposure metering unavailable on this camera.", null)
                            return@post
                        }
                        var attempts = 0
                        var attempt: ((Int) -> Unit)? = null
                        attempt = { trigger ->
                            try {
                                session!!.capture(request(shutter, false, aeTrigger = trigger),
                                    object : CameraCaptureSession.CaptureCallback() {
                                        override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                                            val actual = runCatching { resultForActiveCamera(data) }.getOrNull()
                                            val state = actual?.get(CaptureResult.CONTROL_AE_STATE)
                                            lastActualExposureNs = actual?.get(CaptureResult.SENSOR_EXPOSURE_TIME)
                                            lastActualIso = actual?.get(CaptureResult.SENSOR_SENSITIVITY)
                                            lastAeState = state
                                            val converged = state == CaptureResult.CONTROL_AE_STATE_CONVERGED ||
                                                state == CaptureResult.CONTROL_AE_STATE_LOCKED
                                            if ((converged || attempts >= 12) && lastActualExposureNs != null && lastActualIso != null) {
                                                result.success(mapOf(
                                                    "exposureNs" to lastActualExposureNs!!,
                                                    "iso" to lastActualIso!!,
                                                    "converged" to converged))
                                            } else if (attempts < 12) {
                                                attempts++
                                                attempt?.invoke(CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_IDLE)
                                            } else {
                                                result.error("camera", "Auto-exposure did not converge.", null)
                                            }
                                        }
                                        override fun onCaptureFailed(s: CameraCaptureSession, r: CaptureRequest, f: CaptureFailure) {
                                            result.error("camera", "Exposure metering request failed.", null)
                                        }
                                    }, worker)
                            } catch (e: Exception) {
                                result.error("camera", e.message ?: "Exposure metering failed.", null)
                            }
                        }
                        attempt?.invoke(CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_START)
                    }
                }
                "gyroReset" -> {
                    gyroZeroNs = latestGyroNs()
                    result.success(null)
                }
                "gyro" -> result.success(gyroPose())
                "close" -> { shutdown(); result.success(null) }
                "cameras" -> try {
                    val format = call.argument<String>("format") ?: "dng"
                    require(format == "dng" || format == "jpg")
                    require(!opening)
                    captureFormat = if (format == "jpg") ImageFormat.JPEG else ImageFormat.RAW_SENSOR
                    result.success(cameras())
                } catch (e: Exception) { result.error("camera", e.message, null) }
                "start" -> {
                    if (opening || pending != null) {
                        result.error("busy", "Camera is already starting or open.", null)
                        return@setMethodCallHandler
                    }
                    selectedId = call.argument<String>("cameraId")
                    requestedPhysicalCameraId = call.argument<String>("physicalCameraId")
                    activePhysicalCameraId = null
                    pending = result
                    activity.authorize { ok ->
                        if (closed) return@authorize
                        if (!ok) fail("Camera permission denied. Enable it in Settings to take photos.")
                        else { authorized = true; openIfReady() }
                    }
                }
                "adjust", "capture" -> {
                    val rotation = rotation()
                    worker.post {
                        if (closed || session == null || pending != null) {
                            result.error("busy", "Camera unavailable.", null)
                            return@post
                        }
                        try {
                            iso = call.argument<Number>("iso")!!.toInt()
                            shutter = call.argument<Number>("ns")!!.toLong()
                            validateExposure(iso, shutter)
                            val pos = call.argument<Number>("focus")?.toFloat()
                            require(pos == null || (minFocus > 0f && pos in 0f..1f))
                            focus = pos?.let { (1f-it)*minFocus }
                            val tapX = call.argument<Number>("tapX")?.toFloat()
                            val tapY = call.argument<Number>("tapY")?.toFloat()
                            require((tapX == null && tapY == null) ||
                                (tapX != null && tapY != null && tapX in 0f..1f && tapY in 0f..1f))
                            tapNorm = if (tapX != null && tapY != null) tapX to tapY else null
                            val modeArg = call.argument<String>("exposureMode")
                            require(modeArg == null || modeArg in setOf("manual", "av", "tv", "auto"))
                            exposureMode = modeArg ?: if (call.argument<Boolean>("autoExposure") == true) "auto" else "manual"
                            autoExposure = exposureMode != "manual" ||
                                (modeArg == null && call.argument<Boolean>("autoExposure") == true)
                            val meteringArg = call.argument<String>("metering")
                            require(meteringArg == null || meteringArg in setOf("matrix", "center", "spot"))
                            meteringPattern = meteringArg ?: "matrix"
                            val afArg = call.argument<String>("afMode")
                            require(afArg == null || afArg in setOf("afc", "afs", "mf"))
                            afMode = afArg ?: "afc"
                            evIndex = call.argument<Number>("evIndex")?.toInt() ?: 0
                            val evRange = info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)!!
                            require(evRange.contains(evIndex) && (autoExposure || evIndex == 0))
                            require(!autoExposure || CaptureRequest.CONTROL_AE_MODE_ON in
                                (info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf()))
                            awbMode = call.argument<Number>("awbMode")?.toInt() ?: CaptureRequest.CONTROL_AWB_MODE_AUTO
                            require(awbMode != CaptureRequest.CONTROL_AWB_MODE_OFF &&
                                awbMode in (info.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES) ?: intArrayOf()))
                            awbLock = call.argument<Boolean>("awbLock") ?: false
                            require(!awbLock || info.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true)
                            aperture = call.argument<Number>("aperture")?.toFloat()
                            aperture?.let { requested ->
                                require(info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_APERTURE) == true) { "Aperture control unavailable." }
                                require((info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES) ?: floatArrayOf()).any { candidate -> candidate == requested })
                            }
                            zoom = call.argument<Number>("zoom")?.toFloat() ?: 1f
                            require(zoom.isFinite() && zoom in 1f..maxZoom()) { "Digital zoom unsupported for this camera or format." }
                            ois = call.argument<Boolean>("ois") ?: false
                            require(!ois || supportsOis()) { "Optical stabilization unavailable." }
                            val quality = call.argument<Number>("quality")?.toInt() ?: 100
                            require(quality in 1..100)
                            jpegQuality = quality.toByte()
                            torch = call.argument<Boolean>("torch") ?: false
                            require(!torch || info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true)
                            if (call.method == "adjust") {
                                preview()
                                result.success(null)
                            } else {
                                folder = File(call.argument<String>("directory")!!).canonicalFile
                                require(folder.isDirectory && folder.parentFile?.name == "captures" &&
                                    folder.path.startsWith(File(activity.applicationInfo.dataDir).canonicalPath + "/"))
                                var requestedTimes = call.argument<List<Number>>("times")!!.map { it.toLong() }
                                require(requestedTimes.size in 1..7)
                                val gains = call.argument<List<Number>>("isos")?.map { it.toInt() } ?: List(requestedTimes.size) { iso }
                                require(gains.size == requestedTimes.size)
                                require(!autoExposure || requestedTimes.size == 1) { "Automatic exposure is only supported for single shots." }
                                val points = call.argument<List<Number>>("focusPositions")?.map { it.toFloat() }
                                if (points != null) {
                                    require(supportsFocusBracket() && points.size in 2..7 && points.size == requestedTimes.size &&
                                        points.all { it.isFinite() && it in 0f..1f } &&
                                        points.sorted().zipWithNext().all { (a,b) -> b-a >= 0.009999f } &&
                                        requestedTimes.distinct().size == 1 && gains.distinct().size == 1) {
                                        "Unsupported focus bracket; fixed exposure and distinct lens positions required."
                                    }
                                }
                                val offsets = call.argument<List<Number>>("bracketEv")?.map { it.toDouble() }
                                burst = captureFormat == ImageFormat.RAW_SENSOR && points == null &&
                                    requestedTimes.size > 1 && (offsets != null || requestedTimes.distinct().size > 1)
                                bracketEv = emptyList()
                                if (burst) {
                                    require(supportsRawBurst()) { "RAW bracket needs RAW and manual sensor support." }
                                    require(awbMode != CaptureRequest.CONTROL_AWB_MODE_AUTO ||
                                        info.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true) {
                                        "Select a fixed white balance preset before capturing a bracket."
                                    }
                                    require(!autoExposure && gains.all { it == iso }) { "Use one manual ISO for the bracket." }
                                    require(offsets == null || offsets.size == requestedTimes.size) { "EV count mismatch." }
                                    requestedTimes = planBurst(offsets ?: requestedTimes.map { kotlin.math.log2(it.toDouble()/shutter) })
                                    awbLock = awbMode == CaptureRequest.CONTROL_AWB_MODE_AUTO
                                }
                                requestedTimes.zip(gains).forEach { (t, g) -> validateExposure(g, t) }
                                sequenceFocus = points
                                sequenceIso = gains
                                clearPairs()
                                saved.clear()
                                paired.clear()
                                timestamps.clear()
                                sequence = requestedTimes
                                orientation = when (rotation) { 90 -> 6; 180 -> 3; 270 -> 8; else -> 1 }
                                if (!burst && points == null && sequence.size > 1 && minFocus > 0f && focus == null) {
                                    focus = requireNotNull(lens) { "Wait for autofocus before capturing a sequence." }
                                }
                                if (sequence.size > 1 && awbMode == CaptureRequest.CONTROL_AWB_MODE_AUTO) {
                                    require(info.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true) {
                                        "Select a fixed white balance preset before capturing a sequence."
                                    }
                                    awbLock = true
                                }
                                pending = result
                                armTimeout(shutter)
                                // Stop unlocked preview requests from interleaving with the bracket.
                                session!!.stopRepeating()
                                if (burst) {
                                    prepareBurst()
                                    return@post
                                }
                                // Apply sequence locks before the first still request.
                                CrashLog.event("camera", "capture lock frame submitted")
                                session!!.capture(request(shutter.coerceAtMost(100000000L).coerceAtLeast(info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!.lower),false),
                                    object : CameraCaptureSession.CaptureCallback() {
                                        override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                                            CrashLog.event("camera", "capture lock frame completed")
                                            next()
                                        }
                                        override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) { fail("Could not apply capture settings.") }
                                    }, worker)
                            }
                        } catch (e: Exception) {
                            if (pending == null) result.error("settings", e.message, null)
                            else fail(e.message ?: "Capture failed.")
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // Called on main. The reader owns acquired buffers even after the
    // camera session closes, so retire it only after the last writer exits.
    private fun shutdown(reason: String? = null) {
        if (closed) return
        closed = true
        stopGyro()
        worker.post {
            val reply = pending
            pending = null
            clearPairs()
            runCatching { reader?.setOnImageAvailableListener(null, null) }
            runCatching { analysisReader?.setOnImageAvailableListener(null, null) }
            // Drain any frames already queued with the listener detached.
            runCatching {
                while (true) {
                    val frame = analysisReader?.acquireNextImage() ?: break
                    frame.close()
                }
            }
            runCatching { session?.close() }
            runCatching { device?.close() }
            runCatching { surface?.release() }
            session = null
            device = null
            surface = null
            val retired = reader
            reader = null
            val retiredAnalysis = analysisReader
            analysisReader = null
            io.post {
                runCatching { retired?.close() }
                runCatching { retiredAnalysis?.close() }
                ioThread.quitSafely()
                runCatching { gyroThread.quitSafely() }
            }
            thread.quitSafely()
            reply?.error(if (reason == null) "closed" else "capture",
                reason ?: "Camera closed.", null)
        }
    }

    private fun fail(reason: String) {
        main.post {
            if (!closed) {
                shutdown(reason)
                channel.invokeMethod("failed", reason)
            }
        }
    }

    private fun rotation() = (sensorAngle - activity.windowManager.defaultDisplay.rotation*90 + 360) % 360
    private fun transform() {
        if (previewW == 0 || view.width == 0 || view.height == 0) return
        val w = view.width.toFloat()
        val h = view.height.toFloat()
        val swap = rotation() % 180 != 0
        val ratio = if (swap) previewH.toFloat()/previewW else previewW.toFloat()/previewH
        val scale = minOf(w/ratio, h)
        val turn = -90f*activity.windowManager.defaultDisplay.rotation
        view.setTransform(Matrix().apply {
            postRotate(turn, w/2,h/2)
            val sideways = turn % 180 != 0f
            postScale(scale*ratio/(if (sideways) h else w), scale/(if (sideways) w else h), w/2,h/2)
        })
    }
    override fun onSurfaceTextureAvailable(t: SurfaceTexture,w: Int,h: Int): Unit {
        CrashLog.event("surface", "available ${w}x$h")
        openIfReady()
    }
    override fun onSurfaceTextureSizeChanged(t: SurfaceTexture,w: Int,h: Int) {
        CrashLog.event("surface", "sizeChanged ${w}x$h")
        transform()
    }
    override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean {
        CrashLog.event("surface", "destroyed")
        fail("Preview interrupted. Reopen the camera.")
        return true
    }
    override fun onSurfaceTextureUpdated(t: SurfaceTexture) { scopeSampler.updated() }

    @SuppressLint("MissingPermission")
    private fun openIfReady() {
        val texture = view.surfaceTexture ?: return
        if (closed || !authorized || opening) return
        opening = true
        try {
            val ids = eligibleIds()
            val id = selectedId?.takeIf { it in ids } ?: if (selectedId == null)
                ids.firstOrNull { manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK }
                else null
            if (id == null) return fail("Selected camera cannot capture the requested manual format.")
            val logicalInfo = manager.getCameraCharacteristics(id)
            info = logicalInfo
            val physicalId = requestedPhysicalCameraId
            if (physicalId != null) {
                require(captureFormat == ImageFormat.JPEG) { "Physical-lens routing currently supports JPEG only; use the logical camera for RAW DNG." }
                require(Build.VERSION.SDK_INT >= 28) { "Physical lens routing requires Android 9 or newer." }
                require(physicalId in logicalInfo.physicalCameraIds) { "Selected physical lens is not part of this logical camera." }
                info = manager.getCameraCharacteristics(physicalId)
                val physicalCaps = info.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
                require(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in physicalCaps) {
                    "Selected physical lens does not expose manual sensor controls."
                }
                val physicalKeys = info.availableCaptureRequestKeys ?: emptyList()
                val requiredKeys = listOf(
                    CaptureRequest.CONTROL_AE_MODE,
                    CaptureRequest.SENSOR_EXPOSURE_TIME,
                    CaptureRequest.SENSOR_SENSITIVITY,
                    CaptureRequest.SENSOR_FRAME_DURATION,
                    CaptureRequest.CONTROL_AWB_MODE,
                    CaptureRequest.CONTROL_AF_MODE
                )
                require(requiredKeys.all { it in physicalKeys }) {
                    "Selected physical lens does not expose the required manual camera controls."
                }
            }
            val streamInfo = info
            sensorAngle = streamInfo.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
            minFocus = info.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
            val map = streamInfo.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)!!
            val rawSizes = (map.getOutputSizes(captureFormat) ?: emptyArray())
                .distinctBy { it.width to it.height }
                .sortedByDescending { it.width.toLong() * it.height }
            require(rawSizes.isNotEmpty()) { "Camera does not expose the requested capture format." }
            var rawSize = rawSizes.first()
            val outputs = map.getOutputSizes(SurfaceTexture::class.java) ?: emptyArray()
            require(outputs.isNotEmpty()) { "Camera does not expose a preview stream." }
            val metrics = activity.resources.displayMetrics
            val displayMax = maxOf(metrics.widthPixels, metrics.heightPixels).coerceAtLeast(640)
            val previewCap = minOf(1920, displayMax)
            val previewSize = outputs.filter {
                it.width <= previewCap && it.height <= minOf(1080, displayMax)
            }.minByOrNull {
                kotlin.math.abs(it.width.toDouble()/it.height-rawSize.width.toDouble()/rawSize.height) +
                    kotlin.math.abs(it.width-1280)*0.00001
            } ?: outputs.minByOrNull { it.width.toLong() * it.height }!!
            previewW = previewSize.width
            previewH = previewSize.height
            texture.setDefaultBufferSize(previewW,previewH)
            transform()
            surface = Surface(texture)
            if (captureFormat == ImageFormat.RAW_SENSOR) {
                rawWidth = rawSize.width
                rawHeight = rawSize.height
                synchronized(slotLock) {
                    rawPool.clear()
                    allocatedSlots = 0
                }
            } else {
                rawWidth = 0
                rawHeight = 0
            }
            startGyro()
            // Cameras pipeline several buffers before the listener drains them.
            // maxFrames + 4 gives the HAL room for an entire burst plus margin
            // without stalling; the app copies and closes each Image immediately.
            reader = createCaptureReader(rawSize)
            // Negotiate a low-resolution YUV stream for live analysis. The
            // capture and preview outputs remain mandatory; if the device
            // rejects the three-output combination, retry without analysis.
            val analysisSize = map.getOutputSizes(ImageFormat.YUV_420_888)
                ?.filter { it.width <= 640 && it.height <= 480 }
                ?.maxByOrNull { it.width.toLong() * it.height }
            if (analysisSize != null) {
                analysisW = analysisSize.width
                analysisH = analysisSize.height
                analysisReader = ImageReader.newInstance(analysisW, analysisH,
                    ImageFormat.YUV_420_888, 2).also { analysis ->
                    analysis.setOnImageAvailableListener({ source ->
                        if (!closed) try {
                            val frame = source.acquireLatestImage() ?: return@setOnImageAvailableListener
                            frame.use { image ->
                                val plane = image.planes.firstOrNull() ?: return@use
                                val buffer = plane.buffer
                                val base = buffer.position()
                                val rowStride = plane.rowStride
                                val pixelStride = plane.pixelStride
                                val stepX = maxOf(1, image.width / 128)
                                val stepY = maxOf(1, image.height / 96)
                                val histogram = IntArray(16)
                                var total = 0L
                                var count = 0
                                var y = 0
                                while (y < image.height) {
                                    var x = 0
                                    while (x < image.width) {
                                        val index = base + y * rowStride + x * pixelStride
                                        if (index < buffer.limit()) {
                                            val value = buffer.get(index).toInt() and 0xff
                                            histogram[value / 16]++
                                            total += value
                                            count++
                                        }
                                        x += stepX
                                    }
                                    y += stepY
                                }
                                if (count > 0) {
                                    analysisMeanLuma = total.toDouble() / count
                                    analysisHistogram = histogram
                                }
                            }
                        } catch (_: Exception) { /* Analysis is optional; capture remains independent. */ }
                    }, worker)
                }
            } else {
                analysisW = 0
                analysisH = 0
                analysisReader = null
            }
            manager.openCamera(id,object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    // The open callback can arrive after disposal. Main stays
                    // alive even when the camera worker has already quit.
                    if (closed || !worker.post { configure(camera) }) camera.close()
                }
                private fun configure(camera: CameraDevice) {
                    if (closed) { camera.close(); return }
                    device = camera
                    var fallbackIndex = 0
                    try {
                        fun configureSession(includeAnalysis: Boolean) {
                            val outputs = mutableListOf(surface!!, reader!!.surface)
                            if (includeAnalysis) analysisReader?.surface?.let { outputs.add(it) }
                            val callback = object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigureFailed(s: CameraCaptureSession) {
                                        s.close()
                                        if (closed) return
                                        if (includeAnalysis) {
                                            retireReader(analysisReader)
                                            analysisReader = null
                                            analysisEnabled = false
                                            analysisW = 0
                                            analysisH = 0
                                            configureSession(false)
                                            return
                                        }
                                        if (captureFormat == ImageFormat.RAW_SENSOR &&
                                            fallbackIndex + 1 < rawSizes.size) {
                                            // Some HALs cannot combine the largest RAW
                                            // buffer with the chosen preview. Try the
                                            // next smaller RAW stream before failing.
                                            fallbackIndex++
                                            val next = rawSizes[fallbackIndex]
                                            rawSize = next
                                            val oldReader = reader
                                            reader = createCaptureReader(next)
                                            retireReader(oldReader)
                                            rawWidth = next.width
                                            rawHeight = next.height
                                            synchronized(slotLock) {
                                                rawPool.clear()
                                                allocatedSlots = 0
                                            }
                                            configureSession(false)
                                            return
                                        }
                                        fail("Selected capture format and preview combination is unsupported.")
                                    }
                                    override fun onConfigured(s: CameraCaptureSession) {
                                        if (closed) { s.close(); return }
                                        session = s
                                        activePhysicalCameraId = requestedPhysicalCameraId
                                        analysisEnabled = includeAnalysis
                                        try {
                                        val gain = info.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)!!
                                        val time = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!
                                        val maximum = minOf(time.upper, info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!)
                                        val reconstructed = fallbackIndex > 0
                                        pending?.success(mapOf("schemaVersion" to 1, "platform" to "android",
                                            "captureFormat" to if (captureFormat == ImageFormat.RAW_SENSOR) "dng" else "jpg",
                                            "session" to mapOf(
                                                "physicalCameraId" to (activePhysicalCameraId ?: ""),
                                                "kind" to if (captureFormat == ImageFormat.RAW_SENSOR) "still-raw" else "still-jpeg",
                                                "previewWidth" to previewW, "previewHeight" to previewH,
                                                "captureWidth" to rawSize.width, "captureHeight" to rawSize.height,
                                                "maxFrames" to maxFrames,
                                                "analysis" to mapOf("enabled" to analysisEnabled,
                                                    "width" to analysisW, "height" to analysisH)),
                                            "minIso" to gain.lower, "maxIso" to gain.upper,
                                            "minNs" to time.lower, "maxNs" to maximum, "maxFrames" to maxFrames, "rawBurst" to supportsRawBurst(),
                                            "focusBracket" to supportsFocusBracket(),
                                            "maxZoom" to maxZoom(), "ois" to supportsOis(),
                                            "focus" to (minFocus > 0f), "camera" to "${rawSize.width} × ${rawSize.height}",
                                            "sidecarSchema" to 2, "gyro" to (gyroSensor != null),
                                            "zeroShutterLag" to false,
                                            "tapMetering" to ((info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AF) ?: 0) > 0 &&
                                                CaptureRequest.CONTROL_AF_REGIONS in (info.availableCaptureRequestKeys ?: emptyList())),
                                            "rawSizeReduced" to reconstructed,
                                            "rollingShutterSkewNs" to (if (Build.VERSION.SDK_INT >= 28)
                                                info.get(CameraCharacteristics.Key<Long>("android.sensor.rollingShutterSkew", Long::class.java)) else null),
                                            "hardwareLevel" to info.get(CameraCharacteristics.INFO_SUPPORTED_HARDWARE_LEVEL),
                                            "autoExposure" to (CaptureRequest.CONTROL_AE_MODE_ON in (info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf())),
                                            "evMin" to (info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)?.lower ?: 0),
                                            "evMax" to (info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)?.upper ?: 0),
                                            "evStep" to (info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toDouble() ?: 0.0),
                                            "awbModes" to (info.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES)?.filter { it != CaptureRequest.CONTROL_AWB_MODE_OFF } ?: emptyList<Int>()),
                                            "awbLock" to (info.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true),
                                            "apertureControl" to (info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_APERTURE) == true),
                                            "apertures" to (info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.distinct()?.sorted() ?: emptyList<Float>()),
                                            "torch" to (info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true)))
                                        pending = null
                                        } catch (e: Exception) { fail("Manual ranges unavailable.") }
                                    }
                            }
                            val physicalId = requestedPhysicalCameraId
                            if (physicalId == null) {
                                camera.createCaptureSession(outputs, callback, worker)
                            } else {
                                if (Build.VERSION.SDK_INT < 28) {
                                    fail("Physical lens routing requires Android 9 or newer.")
                                    return
                                }
                                val configurations = outputs.map { output ->
                                    OutputConfiguration(output).apply { setPhysicalCameraId(physicalId) }
                                }
                                val executor = java.util.concurrent.Executor { command ->
                                    if (!worker.post(command)) command.run()
                                }
                                camera.createCaptureSession(SessionConfiguration(
                                    SessionConfiguration.SESSION_REGULAR,
                                    configurations,
                                    executor,
                                    callback
                                ))
                            }
                        }
                        configureSession(analysisReader != null)
                    } catch (e: Exception) { fail(e.message ?: "Could not create camera session.") }
                }
                override fun onDisconnected(camera: CameraDevice) { camera.close(); fail("Camera disconnected.") }
                override fun onError(camera: CameraDevice, error: Int) { camera.close(); fail("Camera error $error") }
            },main)
        } catch (e: Exception) { fail(e.message ?: "Camera unavailable.") }
    }

    private fun <T> setCameraKey(builder: CaptureRequest.Builder, key: CaptureRequest.Key<T>, value: T) {
        val physicalId = requestedPhysicalCameraId
        if (physicalId != null) {
            require(Build.VERSION.SDK_INT >= 28) { "Physical camera controls require Android 9 or newer." }
            require(key in (info.availableCaptureRequestKeys ?: emptyList())) {
                "Selected physical lens does not support ${key.name}."
            }
            builder.setPhysicalCameraKey(key, value, physicalId)
        } else {
            builder.set(key, value)
        }
    }

    private fun request(time: Long, still: Boolean, gain: Int = iso, index: Int? = null,
                        trigger: Int = CaptureRequest.CONTROL_AF_TRIGGER_IDLE,
                        aeTrigger: Int = CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_IDLE,
                        displayPreview: Boolean = false): CaptureRequest {
        val kind = if (still) CameraDevice.TEMPLATE_STILL_CAPTURE else CameraDevice.TEMPLATE_PREVIEW
        return device!!.createCaptureRequest(kind).apply {
            if (index != null) setTag(index)
            addTarget(if (still) reader!!.surface else surface!!)
            if (still && captureFormat == ImageFormat.JPEG) {
                set(CaptureRequest.JPEG_QUALITY,jpegQuality)
                set(CaptureRequest.JPEG_ORIENTATION,when (orientation) { 6 -> 90; 3 -> 180; 8 -> 270; else -> 0 })
            }
            // The repeating DISPLAY preview must honor manual exposure
            // (WYSIWYG): forcing AE there made ISO/shutter changes invisible
            // until capture. Internal focus/AE-settle loop requests (not
            // displayPreview) keep AE so a long manual shutter cannot starve
            // convergence checks during a bracket.
            val aeModes = info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf()
            val previewAuto = !still && !displayPreview && CaptureRequest.CONTROL_AE_MODE_ON in aeModes
            if (autoExposure || previewAuto) {
                setCameraKey(this, CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_ON)
                val comp = if (autoExposure) evIndex else 0
                val range = info.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
                if (range != null && range.contains(comp))
                    setCameraKey(this, CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION,comp)
                if (autoExposure && aeTrigger != CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_IDLE)
                    setCameraKey(this, CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER,aeTrigger)
                if (exposureMode == "tv" && still &&
                    info.availableCaptureRequestKeys?.contains(CaptureRequest.SENSOR_FRAME_DURATION) == true) {
                    // Shutter priority: hold the frame duration at the
                    // requested shutter; AE varies sensitivity. Many HALs
                    // treat this as a target, so actuals are reported back
                    // via the aeSnapshot/preview cache rather than claimed.
                    val maxDuration = info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!
                    setCameraKey(this, CaptureRequest.SENSOR_FRAME_DURATION, minOf(maxDuration, maxOf(time, 33333333L)))
                }
            } else {
                setCameraKey(this, CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_OFF)
                setCameraKey(this, CaptureRequest.SENSOR_EXPOSURE_TIME,time)
                setCameraKey(this, CaptureRequest.SENSOR_SENSITIVITY,gain)
                val maxDuration = info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!
                setCameraKey(this, CaptureRequest.SENSOR_FRAME_DURATION,minOf(maxDuration,maxOf(time,33333333L)))
            }
            if (meteringPattern != "matrix" && tapNorm == null &&
                (info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0 &&
                CaptureRequest.CONTROL_AE_REGIONS in (info.availableCaptureRequestKeys ?: emptyList())) {
                // Pattern metering without a tap: center-weighted (half
                // frame) or spot (eighth frame) at frame center. A tap
                // overrides this below with its own AF/AE regions.
                val active = info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
                if (active != null) {
                    val frac = if (meteringPattern == "spot") 8 else 2
                    val rw = maxOf(100, active.width() / frac)
                    val rh = maxOf(100, active.height() / frac)
                    val cx = (active.left + active.right) / 2
                    val cy = (active.top + active.bottom) / 2
                    val rect = Rect(cx - rw / 2, cy - rh / 2, cx - rw / 2 + rw, cy - rh / 2 + rh)
                    setCameraKey(this, CaptureRequest.CONTROL_AE_REGIONS,
                        arrayOf(MeteringRectangle(rect, 1000)))
                }
            }
            setCameraKey(this, CaptureRequest.CONTROL_AWB_MODE,awbMode)
            if (info.get(CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE) == true) setCameraKey(this, CaptureRequest.CONTROL_AWB_LOCK,awbLock)
            aperture?.let { setCameraKey(this, CaptureRequest.LENS_APERTURE,it) }
            // EIS is separate from OIS. Disable EIS even on RAW lenses
            // without optical stabilization, when the control is advertised.
            if (canDisableVideoStabilization())
                setCameraKey(this, CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
            if (CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF in
                (info.get(CameraCharacteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION) ?: intArrayOf()) &&
                info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE) == true)
                setCameraKey(this, CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE,if (ois) CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_ON else CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE_OFF)
            if (captureFormat == ImageFormat.JPEG && zoom > 1f) {
                val active = requireNotNull(info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE))
                val w = (active.width()/zoom).toInt().coerceAtLeast(2)
                val h = (active.height()/zoom).toInt().coerceAtLeast(2)
                val left = active.left + (active.width()-w)/2
                val top = active.top + (active.height()-h)/2
                setCameraKey(this, CaptureRequest.SCALER_CROP_REGION,Rect(left,top,left+w,top+h))
            }
            if (info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true)
                setCameraKey(this, CaptureRequest.FLASH_MODE,if (torch) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF)
            if (focus == null && afMode != "mf") {
                val modes = info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()
                val af = when {
                    afMode == "afs" && CaptureRequest.CONTROL_AF_MODE_AUTO in modes ->
                        CaptureRequest.CONTROL_AF_MODE_AUTO
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE in modes -> CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                    CaptureRequest.CONTROL_AF_MODE_AUTO in modes -> CaptureRequest.CONTROL_AF_MODE_AUTO
                    else -> CaptureRequest.CONTROL_AF_MODE_OFF
                }
                setCameraKey(this, CaptureRequest.CONTROL_AF_MODE, af)
                if (af != CaptureRequest.CONTROL_AF_MODE_OFF) {
                    val effectiveTrigger = when {
                        tapNorm != null && trigger == CaptureRequest.CONTROL_AF_TRIGGER_IDLE ->
                            CaptureRequest.CONTROL_AF_TRIGGER_START
                        afMode == "afs" && still -> CaptureRequest.CONTROL_AF_TRIGGER_START
                        else -> trigger
                    }
                    setCameraKey(this, CaptureRequest.CONTROL_AF_TRIGGER, effectiveTrigger)
                }
            } else {
                setCameraKey(this, CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_OFF)
                val dist = focus ?: (minFocus * 0.5f)
                if (info.availableCaptureRequestKeys?.contains(CaptureRequest.LENS_FOCUS_DISTANCE) == true)
                    setCameraKey(this, CaptureRequest.LENS_FOCUS_DISTANCE, dist)
            }
            // Tap metering: map the view-normalized tap into sensor/active
            // array coordinates (un-rotating by the effective display
            // rotation) and set AF/AE metering rectangles when the HAL
            // advertises them. This is an approximation under preview
            // center-crop; the applied rect is recorded in the sidecar.
            tapNorm?.let { (tx, ty) ->
                val active = info.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
                if (active != null) {
                    var sx = tx.toDouble(); var sy = ty.toDouble()
                    when (((rotation() % 360) + 360) % 360) {
                        90 -> { val t = sx; sx = sy; sy = 1.0 - t }
                        180 -> { sx = 1.0 - sx; sy = 1.0 - sy }
                        270 -> { val t = sx; sx = 1.0 - sy; sy = t }
                    }
                    val rw = maxOf(100, active.width() / 6)
                    val rh = maxOf(100, active.height() / 6)
                    val cx = (active.left + sx * active.width()).toInt()
                        .coerceIn(active.left + rw / 2, active.right - rw / 2)
                    val cy = (active.top + sy * active.height()).toInt()
                        .coerceIn(active.top + rh / 2, active.bottom - rh / 2)
                    val rect = Rect(cx - rw / 2, cy - rh / 2, cx - rw / 2 + rw, cy - rh / 2 + rh)
                    lastTapRect = rect
                    val metering = MeteringRectangle(rect, 1000)
                    val keys = info.availableCaptureRequestKeys ?: emptyList()
                    if ((info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AF) ?: 0) > 0 &&
                        CaptureRequest.CONTROL_AF_REGIONS in keys)
                        setCameraKey(this, CaptureRequest.CONTROL_AF_REGIONS, arrayOf(metering))
                    if ((info.get(CameraCharacteristics.CONTROL_MAX_REGIONS_AE) ?: 0) > 0 &&
                        CaptureRequest.CONTROL_AE_REGIONS in keys)
                        setCameraKey(this, CaptureRequest.CONTROL_AE_REGIONS, arrayOf(metering))
                }
            }
        }.build()
    }

    private fun resultForActiveCamera(result: TotalCaptureResult): CaptureResult {
        val physicalId = activePhysicalCameraId ?: return result
        require(Build.VERSION.SDK_INT >= 28)
        return result.physicalCameraResults[physicalId]
            ?: throw IllegalStateException("Camera did not return metadata for the selected physical lens.")
    }

    private fun preview() {
        val minimum = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!.lower
        session!!.setRepeatingRequest(request(shutter.coerceAtLeast(minimum),false,displayPreview = true),
            object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                    val actual = runCatching { resultForActiveCamera(data) }.getOrNull() ?: return
                    lens = actual.get(CaptureResult.LENS_FOCUS_DISTANCE)
                    lastActualExposureNs = actual.get(CaptureResult.SENSOR_EXPOSURE_TIME)
                    lastActualIso = actual.get(CaptureResult.SENSOR_SENSITIVITY)
                    lastAeState = actual.get(CaptureResult.CONTROL_AE_STATE)
                }
            },worker)
    }

    private fun next() {
        if (closed || pending == null) return
        CrashLog.event("camera", "next frame ${saved.size}/${sequence.size} focus=${sequenceFocus != null} auto=$autoExposure")
        armTimeout(sequence[saved.size])
        val positions = sequenceFocus
        if (positions != null) {
            val target = (1f-positions[saved.size])*minFocus
            focus = target
            settleFocus(target, 0)
        } else if (autoExposure) settleExposure(0)
        else captureStill()
    }

    /** Wait for reported AE convergence before an automatic single shot. */
    private fun settleExposure(attempt: Int) {
        if (closed || pending == null) return
        if (attempt >= 30) {
            fail("Automatic exposure did not converge. No frame was captured.")
            return
        }
        try {
            val trigger = if (attempt == 0) CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_START
                else CaptureRequest.CONTROL_AE_PRECAPTURE_TRIGGER_IDLE
            session!!.capture(request(shutter, false, aeTrigger = trigger),
                object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                        val actual = try { resultForActiveCamera(data) } catch (e: Exception) {
                            return fail(e.message ?: "Physical lens exposure metadata unavailable.")
                        }
                        val state = actual.get(CaptureResult.CONTROL_AE_STATE)
                        if (state == CaptureResult.CONTROL_AE_STATE_CONVERGED ||
                            state == CaptureResult.CONTROL_AE_STATE_LOCKED) captureStill()
                        else settleExposure(attempt + 1)
                    }
                    override fun onCaptureFailed(s: CameraCaptureSession, r: CaptureRequest, f: CaptureFailure) {
                        fail("Exposure settling request failed.")
                    }
                }, worker)
        } catch (e: Exception) { fail(e.message ?: "Exposure settling failed.") }
    }

    private fun focusMatches(data: CaptureResult, target: Float): Boolean {
        val actual = data.get(CaptureResult.LENS_FOCUS_DISTANCE) ?: return false
        return data.get(CaptureResult.LENS_STATE) == CaptureResult.LENS_STATE_STATIONARY &&
            kotlin.math.abs(actual-target) <= maxOf(0.0001f,minFocus*0.005f)
    }

    /** Wait for reported lens position and stationary state, not an arbitrary sleep. */
    private fun settleFocus(target: Float, attempt: Int) {
        if (closed || pending == null) return
        if (attempt >= 20) { fail("Lens did not settle at requested focus. Check saved captures."); return }
        try {
            val minimum = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!.lower
            session!!.capture(request(shutter.coerceAtMost(maxOf(minimum,100000000L)),false),
                object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(s: CameraCaptureSession,r: CaptureRequest,data: TotalCaptureResult) {
                        try {
                            val matched = focusMatches(resultForActiveCamera(data),target)
                            CrashLog.event("camera", "focus settle attempt=$attempt matched=$matched target=$target")
                            if (matched) captureStill() else settleFocus(target,attempt+1)
                        } catch (e: Exception) { fail(e.message ?: "Physical lens focus metadata unavailable.") }
                    }
                    override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) {
                        fail("Focus settling request failed. Check saved captures.")
                    }
                }, worker)
        } catch(e: Exception) { fail(e.message ?: "Focus settling failed.") }
    }

    // AF trigger is a one-shot event. Subsequent requests keep the same AF
    // mode and IDLE trigger, preserving the lock through the whole burst.
    private fun prepareBurst() {
        val modes = info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()
        val useAf = focus == null && minFocus > 0f
        require(!useAf || CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE in modes ||
            CaptureRequest.CONTROL_AF_MODE_AUTO in modes) { "Select manual focus for this camera." }
        val minimum = requireNotNull(info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)).lower
        val time = shutter.coerceAtMost(100000000L).coerceAtLeast(minimum)
        val session = requireNotNull(this.session)
        var fired = false
        var lockAttempts = 0
        val lockStartNs = System.nanoTime()
        var lastUnmet = "lock conditions not yet evaluated"
        // Bounded lock wait: fail in ~3s naming the unmet conditions
        // instead of hanging to the generic 15s capture deadline.
        val lockDeadline = Runnable {
            if (!closed && !fired && pending != null) {
                fired = true
                fail("Camera did not lock for bracketing within 3s: $lastUnmet")
            }
        }
        worker.postDelayed(lockDeadline, 3000L)
        val locks = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                if (closed || fired || pending == null) return
                lockAttempts++
                val actual = try { resultForActiveCamera(data) } catch (e: Exception) {
                    fired = true
                    worker.removeCallbacks(lockDeadline)
                    return fail(e.message ?: "Physical lens metadata unavailable.")
                }
                val state = actual.get(CaptureResult.CONTROL_AF_STATE)
                if (useAf && state == CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED) {
                    fired = true
                    worker.removeCallbacks(lockDeadline)
                    return fail("Autofocus failed. Refocus or choose a fixed distance.")
                }
                val unmet = mutableListOf<String>()
                if (useAf && state != CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED) {
                    unmet += "autofocus not locked (state=$state); tap to focus or choose manual focus"
                }
                var actualFocus: Float? = null
                var lensState: Int? = null
                if (useAf && state == CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED) {
                    val locked = actual.get(CaptureResult.LENS_FOCUS_DISTANCE)
                    if (locked == null || !locked.isFinite() || locked < 0f) {
                        fired = true
                        worker.removeCallbacks(lockDeadline)
                        return fail("Autofocus locked without a usable lens distance.")
                    }
                    // Freeze the autofocus result into every burst request so a
                    // per-request AF re-evaluation cannot drift the bracket.
                    focus = locked
                }
                val targetFocus = focus
                if (targetFocus != null && minFocus > 0f) {
                    actualFocus = actual.get(CaptureResult.LENS_FOCUS_DISTANCE)
                    lensState = actual.get(CaptureResult.LENS_STATE)
                    when {
                        actualFocus == null -> unmet += "no lens distance reported"
                        kotlin.math.abs(actualFocus - targetFocus) > maxOf(0.0001f, minFocus * 0.005f) ->
                            unmet += "lens at $actualFocus diopters, target $targetFocus"
                        lensState != null && lensState != CaptureResult.LENS_STATE_STATIONARY ->
                            unmet += "lens not stationary (state=$lensState) at manual focus; try AF-C or a focus position below 100%"
                    }
                }
                val awbLocked = actual.get(CaptureResult.CONTROL_AWB_LOCK)
                if (awbLock && awbLocked == false) {
                    unmet += "HAL did not honor AWB lock; select a fixed white-balance preset"
                }
                val oisOk = oisMatches(actual)
                if (!oisOk) unmet += "requested stabilization state unconfirmed; toggle OIS"
                lastUnmet = unmet.joinToString("; ").ifEmpty { "none" }
                if (lockAttempts <= 3 || lockAttempts % 20 == 0) {
                    CrashLog.event("camera", "burst lock attempt=$lockAttempts elapsedMs=${(System.nanoTime() - lockStartNs) / 1000000} afState=$state focusDist=$actualFocus target=$targetFocus lensState=$lensState awbLock=$awbLocked oisOk=$oisOk unmet=$lastUnmet")
                }
                if (unmet.isNotEmpty()) return
                fired = true
                worker.removeCallbacks(lockDeadline)
                try {
                    s.stopRepeating()
                    captureStill()
                } catch (e: Exception) { fail(e.message ?: "Cannot begin RAW burst.") }
            }
            override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) {
                if (!closed && !fired) {
                    fired = true
                    worker.removeCallbacks(lockDeadline)
                    fail("Could not lock the camera for bracketing.")
                }
            }
        }
        if (useAf) session.capture(request(time,false,trigger=CaptureRequest.CONTROL_AF_TRIGGER_START),locks,worker)
        session.setRepeatingRequest(request(time,false),locks,worker)
    }

    private fun captureStill() {
        if (closed || pending == null) return
        val ticket = ++shot
        val indices = if (burst) sequence.indices else saved.size..saved.size
        waiting = true
        armTimeout(indices.sumOf { sequence[it] })
        try {
            val requests = indices.map { i -> request(sequence[i],true,sequenceIso[i],i) }
            val callback = object : CameraCaptureSession.CaptureCallback() {
                private fun current() = !closed && waiting && ticket == shot
                override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) {
                    if (current()) fail("Exposure failed (reason ${f.reason}). Check saved captures.")
                }
                override fun onCaptureSequenceAborted(s: CameraCaptureSession, sequenceId: Int) {
                    if (current()) fail("Capture sequence aborted.")
                }
                override fun onCaptureBufferLost(s: CameraCaptureSession,r: CaptureRequest,
                                                 target: Surface,frameNumber: Long) {
                    captureBufferLost++
                    if (current()) fail("Lost still image buffer for frame $frameNumber.")
                }
                override fun onCaptureCompleted(s: CameraCaptureSession,r: CaptureRequest,data: TotalCaptureResult) {
                    if (!current()) return
                    val cameraData = try { resultForActiveCamera(data) } catch (e: Exception) {
                        return fail(e.message ?: "Physical lens capture metadata unavailable.")
                    }
                    val timestamp = cameraData.get(CaptureResult.SENSOR_TIMESTAMP)
                        ?: return fail("Still result has no sensor timestamp.")
                    val index = r.tag as? Int ?: return fail("Missing bracket index.")
                    CrashLog.event("camera", "still completed index=$index ts=$timestamp")
                    if (index !in indices || timestamp in timestamps || index in paired ||
                        results.putIfAbsent(timestamp,cameraData) != null) return fail("Duplicate or invalid capture metadata.")
                    match(timestamp)
                }
            }
            CrashLog.event("camera", "still submitted indices=$indices burst=$burst")
            if (burst) session!!.captureBurst(requests,callback,worker)
            else session!!.capture(requests.single(),callback,worker)
        } catch (e: Exception) { fail(e.message ?: "Still capture failed.") }
    }

    private fun focusVerifiedFor(result: CaptureResult, index: Int): Boolean {
        val positions = sequenceFocus
        if (positions != null) return focusMatches(result, (1f - positions[index]) * minFocus)
        val target = focus ?: return true
        if (minFocus <= 0f) return true
        val actual = result.get(CaptureResult.LENS_FOCUS_DISTANCE) ?: return false
        return kotlin.math.abs(actual - target) <= maxOf(0.0001f, minFocus * 0.005f)
    }

    private fun match(timestamp: Long) {
        if (!waiting || closed) return
        val result = results[timestamp] ?: return
        val frame = frames.remove(timestamp) ?: run {
            CrashLog.event("camera", "metadata before frame ts=$timestamp (waiting for image)")
            return
        }
        results.remove(timestamp)
        val index = result.request.tag as? Int
        if (index == null || index !in sequence.indices || !paired.add(index)) {
            releaseFrame(frame)
            return fail("Duplicate or untagged camera frame.")
        }
        timestamps.add(timestamp)
        if (!burst || paired.size == sequence.size) clearPairs()
        val accepted = io.post {
            try {
                val path = writeFrame(index, frame, result)
                if (closed) return@post
                val verified = focusVerifiedFor(result, index)
                val stabilized = oisMatches(result)
                worker.post {
                    if (!closed && pending != null) {
                        saved[index] = path
                        when {
                            !verified -> fail("Focus moved during capture. Original saved; bracket is incomplete.")
                            !stabilized -> fail("Requested OIS state was not confirmed. Original saved; capture is incomplete.")
                            saved.size == sequence.size -> {
                                val reply = pending
                                pending = null
                                reply?.success(saved.values.toList())
                            }
                            !burst -> next()
                        }
                    }
                }
            } catch (e: Exception) {
                fail("Cannot save frame ${index+1}. ${e.message ?: e.javaClass.simpleName}")
            } catch (_: OutOfMemoryError) {
                fail("Not enough memory to save the camera frame.")
            }
        }
        if (!accepted) {
            releaseFrame(frame)
            fail("Capture writer is unavailable.")
        }
    }

    // The writer exclusively owns frame, including when the view is disposed.
    // The camera Image was already closed by onCameraImage before this runs.
    private fun writeFrame(index: Int, frame: FrameCapture, result: CaptureResult): String {
        var temporary: File? = null
        val warnings = JSONArray()
        try {
            val extension = if (captureFormat == ImageFormat.JPEG) "jpg" else "dng"
            val output = File(folder, "frame-${index+1}.$extension")
            require(!output.exists()) { "Capture already exists." }
            val tmp = File(folder, "capture-${java.util.UUID.randomUUID()}.part")
            temporary = tmp
            if (captureFormat == ImageFormat.RAW_SENSOR) {
                val raw = frame.raw ?: throw IllegalStateException("RAW frame is missing its buffer.")
                val wire = buildDngWire(frame, info, result, orientation)
                val rc = NativeDng.write(raw.buffer, raw.width * raw.height * 2,
                    wire, wire.capacity(), tmp.absolutePath)
                if (rc != 0) throw IllegalStateException("DNG writer rejected frame (code $rc).")
            } else {
                val bytes = frame.jpeg ?: throw IllegalStateException("JPEG frame is missing its bytes.")
                FileOutputStream(tmp).use { out ->
                    out.write(bytes)
                    out.fd.sync()
                }
            }
            require(tmp.length() > 0L) { "Empty camera output." }
            require(!output.exists() && tmp.renameTo(output)) { "Cannot commit captured image." }
            temporary = null

            val verified = focusVerifiedFor(result, index)
            val stabilized = oisMatches(result)
            if (!verified) warnings.put("focus_moved")
            if (!stabilized) warnings.put("ois_state_mismatch")
            val lensState = result.get(CaptureResult.LENS_STATE)
            if (minFocus > 0f && lensState != null && lensState != CaptureResult.LENS_STATE_STATIONARY)
                warnings.put("lens_not_stationary")
            if (autoExposure) {
                val ae = result.get(CaptureResult.CONTROL_AE_STATE)
                if (ae != CaptureResult.CONTROL_AE_STATE_CONVERGED &&
                    ae != CaptureResult.CONTROL_AE_STATE_LOCKED)
                    warnings.put("ae_not_converged")
            }
            val focusPositions = sequenceFocus
            val focusOk = focusPositions?.let { focusMatches(result, (1f - it[index]) * minFocus) }
            val timestampNs = result.get(CaptureResult.SENSOR_TIMESTAMP)
            val skewNs = if (Build.VERSION.SDK_INT >= 28)
                result.get(CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW) else null
            val gyroStart = (timestampNs ?: 0L) - 5_000_000L
            val gyroEnd = (timestampNs ?: 0L) + (skewNs ?: 0L).toLong() + 5_000_000L
            val noise = result.get(CaptureResult.SENSOR_NOISE_PROFILE)
            val noiseJson = JSONArray()
            noise?.forEach { pair -> noiseJson.put(JSONArray().put(pair.first).put(pair.second)) }
            val dynamicBlack = result.get(CaptureResult.SENSOR_DYNAMIC_BLACK_LEVEL)
            val staticBlack = info.get(CameraCharacteristics.SENSOR_BLACK_LEVEL_PATTERN)
            val faces = result.get(CaptureResult.STATISTICS_FACES)
            val shadingMap = result.get(CaptureResult.STATISTICS_LENS_SHADING_CORRECTION_MAP)
            val shadingJson = shadingMap?.let { map ->
                val gains = FloatArray(map.gainFactorCount)
                map.copyGainFactors(gains, 0)
                val arr = JSONArray()
                for (v in gains) arr.put(v.toDouble())
                JSONObject()
                    .put("rows", map.rowCount)
                    .put("columns", map.columnCount)
                    .put("gains", arr)
            } ?: JSONObject.NULL
            val record = JSONObject()
                .put("schema", 2)
                .put("file", output.name)
                .put("cameraId", selectedId)
                .putNullable("physicalCameraId", activePhysicalCameraId)
                .put("bracketIndex", index)
                .putNullable("bracketEv", bracketEv.getOrNull(index))
                .put("requestedAwbLock", awbLock)
                .put("requestedAwbMode", awbMode)
                .putNullable("actualAwbMode", result.get(CaptureResult.CONTROL_AWB_MODE))
                .putNullable("awbLocked", result.get(CaptureResult.CONTROL_AWB_LOCK))
                .putNullable("afState", result.get(CaptureResult.CONTROL_AF_STATE))
                .putNullable("aeState", result.get(CaptureResult.CONTROL_AE_STATE))
                .putNullable("videoStabilization", result.get(CaptureResult.CONTROL_VIDEO_STABILIZATION_MODE))
                .putNullable("sensorTimestampNs", timestampNs)
                .putNullable("actualExposureNs", result.get(CaptureResult.SENSOR_EXPOSURE_TIME))
                .putNullable("actualIso", result.get(CaptureResult.SENSOR_SENSITIVITY))
                .putNullable("actualAperture", result.get(CaptureResult.LENS_APERTURE)?.toDouble())
                .putNullable("focusDiopters", result.get(CaptureResult.LENS_FOCUS_DISTANCE)?.toDouble())
                .put("requestedIso", if (autoExposure) JSONObject.NULL else sequenceIso[index])
                .put("requestedExposureNs", if (autoExposure) JSONObject.NULL else sequence[index])
                .put("automaticExposure", autoExposure)
                .put("requestedExposureMode", exposureMode)
                .put("meteringPattern", meteringPattern)
                .put("afMode", afMode)
                .put("requestedZoom", zoom.toDouble())
                .putNullable("actualCropRegion", result.get(CaptureResult.SCALER_CROP_REGION)?.flattenToString())
                .put("requestedOis", ois)
                .putNullable("actualOisMode", result.get(CaptureResult.LENS_OPTICAL_STABILIZATION_MODE))
                .putNullable("focusDistanceCalibration", info.get(CameraCharacteristics.LENS_INFO_FOCUS_DISTANCE_CALIBRATION))
                .putNullable("lensState", lensState)
                .putNullable("rollingShutterSkewNs", skewNs)
                .put("noiseProfile", noiseJson)
                .put("dynamicBlackLevel", dynamicBlack?.let { array ->
                    JSONArray().also { arr -> for (v in array) arr.put(v.toDouble()) }
                } ?: JSONObject.NULL)
                .put("blackLevelPattern", staticBlack?.let { pattern ->
                    JSONArray().also { arr ->
                        for (i in 0 until 4) arr.put(pattern.getOffsetForIndex(i % 2, i / 2))
                    }
                } ?: JSONObject.NULL)
                .putNullable("whiteLevel", info.get(CameraCharacteristics.SENSOR_INFO_WHITE_LEVEL))
                .putNullable("lensShadingMapMode", result.get(CaptureResult.STATISTICS_LENS_SHADING_MAP_MODE))
                .put("lensShading", shadingJson)
                .put("rawLensShadingApplied",
                    info.get(CameraCharacteristics.SENSOR_INFO_LENS_SHADING_APPLIED) ?: JSONObject.NULL)
                .put("faceCount", faces?.size ?: 0)
                .put("gyro", gyroWindow(gyroStart, gyroEnd))
                .put("tapMetering", lastTapRect?.let { rect ->
                    JSONObject()
                        .put("left", rect.left).put("top", rect.top)
                        .put("right", rect.right).put("bottom", rect.bottom)
                } ?: JSONObject.NULL)
                .putNullable("requestedFocusPosition", focusPositions?.get(index)?.toDouble())
                .putNullable("focusVerified", focusOk)
                .put("accepted", warnings.length() == 0)
                .put("warnings", warnings)
            val sidecar = File(folder, "frame-${index+1}.json")
            val metadataFile = File.createTempFile("metadata-", ".part", folder)
            temporary = metadataFile
            FileOutputStream(metadataFile).use { stream ->
                stream.write(record.toString().toByteArray(Charsets.UTF_8))
                stream.fd.sync()
            }
            require(!sidecar.exists() && metadataFile.renameTo(sidecar)) {
                "Image saved but metadata could not be committed."
            }
            temporary = null
            return output.canonicalPath
        } finally {
            releaseFrame(frame)
            temporary?.delete()
        }
    }
}

/** Optional bounded SDR preview readback. Does not add a camera output or touch originals. */
internal class PreviewScopeSampler(private val view: TextureView) {
    private var generation = 0L
    private var delivered = -1L
    fun updated() { generation++ }
    fun read(sample: Boolean): Map<String,Any> {
        val context = view.context
        val result = mutableMapOf<String,Any>(
            "scopeAvailable" to true, "storageBytes" to context.filesDir.usableSpace)
        val power = context.getSystemService(PowerManager::class.java)
        val battery = context.getSystemService(BatteryManager::class.java)
        val charge = battery?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        if (charge != null && charge in 0..100) result["batteryPercent"] = charge
        var hot = false
        if (Build.VERSION.SDK_INT >= 29 && power != null) {
            val state = power.currentThermalStatus
            result["thermal"] = when (state) {
                PowerManager.THERMAL_STATUS_NONE -> "Nominal"
                PowerManager.THERMAL_STATUS_LIGHT -> "Light"
                PowerManager.THERMAL_STATUS_MODERATE -> "Moderate"
                PowerManager.THERMAL_STATUS_SEVERE -> "Severe"
                PowerManager.THERMAL_STATUS_CRITICAL -> "Critical"
                PowerManager.THERMAL_STATUS_EMERGENCY -> "Emergency"
                PowerManager.THERMAL_STATUS_SHUTDOWN -> "Shutdown"
                else -> "Unknown"
            }
            hot = state >= PowerManager.THERMAL_STATUS_SEVERE
        }
        if (!sample) return result
        if (hot) {
            result["reason"] = "Preview scopes suspended by thermal status."
            return result
        }
        if (!view.isAvailable || view.width <= 0 || view.height <= 0 || generation == 0L || generation == delivered) {
            result["reason"] = "Waiting for a fresh camera preview."
            return result
        }
        val scale = 128.0 / maxOf(view.width,view.height)
        val w = maxOf(1,(view.width*scale).toInt())
        val h = maxOf(1,(view.height*scale).toInt())
        // A small bitmap, one RGB payload, at most one outstanding request.
        val bitmap = try { view.getBitmap(w,h) } catch (_: Exception) { null }
        if (bitmap == null) {
            result["reason"] = "Preview readback unavailable on this device."
            return result
        }
        try {
            val pixels = IntArray(w*h)
            bitmap.getPixels(pixels,0,w,0,0,w,h)
            val rgb = ByteArray(w*h*3)
            for (n in pixels.indices) {
                rgb[3*n] = (pixels[n] shr 16).toByte()
                rgb[3*n+1] = (pixels[n] shr 8).toByte()
                rgb[3*n+2] = pixels[n].toByte()
            }
            result["width"] = w; result["height"] = h; result["rgb"] = rgb
            result["signal"] = "preview-rgb8"
            delivered = generation
        } finally { bitmap.recycle() }
        return result
    }
}
