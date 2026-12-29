package com.hdrer.hdrer_studio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.camera2.*
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.media.Image
import android.media.ImageReader
import android.os.*
import android.view.*
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.*
import io.flutter.plugin.platform.*
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONObject
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.roundToLong

private const val CAMERA = "hdrer/pro-camera"
private const val VIDEO = "hdrer/pro-video"

class MainActivity : FlutterActivity() {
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
    // Both callbacks and all cross-map transitions run on worker. Only a
    // detached pair is handed to io. Tags preserve request order. Only one
    // bracket can own the reader until all its writes have completed.
    private val maxFrames = 7
    private var burst = false
    private var bracketEv = emptyList<Double>()
    private val paired = mutableSetOf<Int>()
    private val timestamps = mutableSetOf<Long>()
    private val images = ConcurrentHashMap<Long, Image>()
    private val results = ConcurrentHashMap<Long, CaptureResult>()
    private var waiting = false
    private var shot = 0L
    private val deadline = Runnable {
        if (!closed && pending != null) fail("Camera timed out waiting for a capture or its matching metadata.")
    }

    private fun armTimeout(exposureNs: Long) {
        worker.removeCallbacks(deadline)
        worker.postDelayed(deadline, 15000L + exposureNs / 1000000L)
    }

    private fun clearPairs() {
        waiting = false
        worker.removeCallbacks(deadline)
        for (image in images.values) runCatching { image.close() }
        images.clear()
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
        channel.setMethodCallHandler { call, result ->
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
                        )
                    ))
                }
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
                            autoExposure = call.argument<Boolean>("autoExposure") ?: false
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
                                session!!.capture(request(shutter.coerceAtMost(100000000L).coerceAtLeast(info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!.lower),false),
                                    object : CameraCaptureSession.CaptureCallback() {
                                        override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) { next() }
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
        worker.post {
            val reply = pending
            pending = null
            clearPairs()
            runCatching { reader?.setOnImageAvailableListener(null, null) }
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
    override fun onSurfaceTextureAvailable(t: SurfaceTexture,w: Int,h: Int) = openIfReady()
    override fun onSurfaceTextureSizeChanged(t: SurfaceTexture,w: Int,h: Int) = transform()
    override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean {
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
            val size = map.getOutputSizes(captureFormat).maxByOrNull { it.width.toLong()*it.height }!!
            val outputs = map.getOutputSizes(SurfaceTexture::class.java)
            val previewSize = outputs.filter { it.width <= 1920 && it.height <= 1080 }
                .minByOrNull { kotlin.math.abs(it.width.toDouble()/it.height-size.width.toDouble()/size.height) +
                    kotlin.math.abs(it.width-1280)*0.00001 } ?: outputs.last()
            previewW = previewSize.width
            previewH = previewSize.height
            texture.setDefaultBufferSize(previewW,previewH)
            transform()
            surface = Surface(texture)
            // The reader is attached before Flutter chooses a bracket length.
            val buffers = if (captureFormat == ImageFormat.RAW_SENSOR) maxFrames + 2 else 2
            reader = ImageReader.newInstance(size.width,size.height,captureFormat,buffers).also {
                it.setOnImageAvailableListener({ source ->
                    if (!closed) try {
                        val image = source.acquireNextImage() ?: return@setOnImageAvailableListener
                        var retained = false
                        try {
                            if (!waiting || pending == null) return@setOnImageAvailableListener
                            val timestamp = image.timestamp
                            if (timestamp in timestamps || images.putIfAbsent(timestamp, image) != null)
                                return@setOnImageAvailableListener
                            retained = true
                            match(timestamp)
                        } finally {
                            if (!retained) image.close()
                        }
                    } catch (e: Exception) { fail(e.message ?: "Cannot acquire camera frame.") }
                }, worker)
            }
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
                                        val index = y * rowStride + x * pixelStride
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
                    try {
                        fun configureSession(includeAnalysis: Boolean) {
                            val outputs = mutableListOf(surface!!, reader!!.surface)
                            if (includeAnalysis) analysisReader?.surface?.let { outputs.add(it) }
                            val callback = object : CameraCaptureSession.StateCallback() {
                                    override fun onConfigureFailed(s: CameraCaptureSession) {
                                        s.close()
                                        if (includeAnalysis && !closed) {
                                            runCatching { analysisReader?.close() }
                                            analysisReader = null
                                            analysisEnabled = false
                                            analysisW = 0
                                            analysisH = 0
                                            configureSession(false)
                                        } else fail("Selected capture format and preview combination is unsupported.")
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
                                        pending?.success(mapOf("schemaVersion" to 1, "platform" to "android",
                                            "captureFormat" to if (captureFormat == ImageFormat.RAW_SENSOR) "dng" else "jpg",
                                            "session" to mapOf(
                                                 "physicalCameraId" to (activePhysicalCameraId ?: ""),
                                                "kind" to if (captureFormat == ImageFormat.RAW_SENSOR) "still-raw" else "still-jpeg",
                                                "previewWidth" to previewW, "previewHeight" to previewH,
                                                "captureWidth" to size.width, "captureHeight" to size.height,
                                                "maxFrames" to maxFrames,
                                                "analysis" to mapOf("enabled" to analysisEnabled,
                                                    "width" to analysisW, "height" to analysisH)),
                                            "minIso" to gain.lower, "maxIso" to gain.upper,
                                            "minNs" to time.lower, "maxNs" to maximum, "maxFrames" to maxFrames, "rawBurst" to supportsRawBurst(),
                                            "focusBracket" to supportsFocusBracket(),
                                            "maxZoom" to maxZoom(), "ois" to supportsOis(),
                                            "focus" to (minFocus > 0f), "camera" to "${size.width} × ${size.height}",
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
                        trigger: Int = CaptureRequest.CONTROL_AF_TRIGGER_IDLE): CaptureRequest {
        val kind = if (still) CameraDevice.TEMPLATE_STILL_CAPTURE else CameraDevice.TEMPLATE_PREVIEW
        return device!!.createCaptureRequest(kind).apply {
            if (index != null) setTag(index)
            addTarget(if (still) reader!!.surface else surface!!)
            if (still && captureFormat == ImageFormat.JPEG) {
                set(CaptureRequest.JPEG_QUALITY,jpegQuality)
                set(CaptureRequest.JPEG_ORIENTATION,when (orientation) { 6 -> 90; 3 -> 180; 8 -> 270; else -> 0 })
            }
            if (autoExposure) {
                setCameraKey(this, CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_ON)
                setCameraKey(this, CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION,evIndex)
            } else {
                setCameraKey(this, CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_OFF)
                setCameraKey(this, CaptureRequest.SENSOR_EXPOSURE_TIME,time)
                setCameraKey(this, CaptureRequest.SENSOR_SENSITIVITY,gain)
                val maxDuration = info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!
                setCameraKey(this, CaptureRequest.SENSOR_FRAME_DURATION,minOf(maxDuration,maxOf(time,33333333L)))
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
            if (focus == null) {
                val modes = info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()
                val af = when {
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE in modes -> CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                    CaptureRequest.CONTROL_AF_MODE_AUTO in modes -> CaptureRequest.CONTROL_AF_MODE_AUTO
                    else -> CaptureRequest.CONTROL_AF_MODE_OFF
                }
                setCameraKey(this, CaptureRequest.CONTROL_AF_MODE, af)
                if (af != CaptureRequest.CONTROL_AF_MODE_OFF) setCameraKey(this, CaptureRequest.CONTROL_AF_TRIGGER, trigger)
            }
            focus?.let {
                setCameraKey(this, CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_OFF)
                setCameraKey(this, CaptureRequest.LENS_FOCUS_DISTANCE,it)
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
        session!!.setRepeatingRequest(request(shutter.coerceAtMost(maxOf(minimum,100000000L)),false),
            object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                    lens = runCatching { resultForActiveCamera(data).get(CaptureResult.LENS_FOCUS_DISTANCE) }.getOrNull()
                }
            },worker)
    }

    private fun next() {
        if (closed || pending == null) return
        armTimeout(sequence[saved.size])
        val positions = sequenceFocus
        if (positions != null) {
            val target = (1f-positions[saved.size])*minFocus
            focus = target
            settleFocus(target, 0)
        } else captureStill()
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
                            if (focusMatches(resultForActiveCamera(data),target)) captureStill() else settleFocus(target,attempt+1)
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
        val locks = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                if (closed || fired || pending == null) return
                val actual = try { resultForActiveCamera(data) } catch (e: Exception) {
                    fired = true
                    return fail(e.message ?: "Physical lens metadata unavailable.")
                }
                val state = actual.get(CaptureResult.CONTROL_AF_STATE)
                if (useAf && state == CaptureResult.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED) {
                    fired = true
                    return fail("Autofocus failed. Refocus or choose a fixed distance.")
                }
                if (useAf && state != CaptureResult.CONTROL_AF_STATE_FOCUSED_LOCKED) return
                if (focus != null && supportsFocusBracket() && !focusMatches(actual,focus!!)) return
                if (awbLock && actual.get(CaptureResult.CONTROL_AWB_LOCK) == false) return
                if (!oisMatches(actual)) return
                fired = true
                try {
                    s.stopRepeating()
                    captureStill()
                } catch (e: Exception) { fail(e.message ?: "Cannot begin RAW burst.") }
            }
            override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) {
                if (!closed && !fired) fail("Could not lock the camera for bracketing.")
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
                    if (index !in indices || timestamp in timestamps || index in paired ||
                        results.putIfAbsent(timestamp,cameraData) != null) return fail("Duplicate or invalid capture metadata.")
                    match(timestamp)
                }
            }
            if (burst) session!!.captureBurst(requests,callback,worker)
            else session!!.capture(requests.single(),callback,worker)
        } catch (e: Exception) { fail(e.message ?: "Still capture failed.") }
    }

    private fun match(timestamp: Long) {
        if (!waiting || closed) return
        val result = results[timestamp] ?: return
        val image = images.remove(timestamp) ?: return
        results.remove(timestamp)
        val index = result.request.tag as? Int
        if (index == null || index !in sequence.indices || !paired.add(index)) {
            image.close()
            return fail("Duplicate or untagged camera frame.")
        }
        timestamps.add(timestamp)
        if (!burst || paired.size == sequence.size) clearPairs()
        val accepted = io.post {
            try {
                val path = writeFrame(index, image, result)
                if (closed) return@post
                val verified = sequenceFocus?.let { focusMatches(result,(1f-it[index])*minFocus) } ?: true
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
            image.close()
            fail("Capture writer is unavailable.")
        }
    }

    // The writer exclusively owns image, including when the view is disposed.
    // Release native resources before syncing metadata or starting another shot.
    private fun writeFrame(index: Int, image: Image, result: CaptureResult): String {
        var temporary: File? = null
        try {
            val output: File
            val tmp: File
            var stream: FileOutputStream? = null
            try {
                var creator: DngCreator? = null
                try {
                    val extension = if (captureFormat == ImageFormat.JPEG) "jpg" else "dng"
                    output = File(folder, "frame-${index+1}.$extension")
                    require(!output.exists()) { "Capture already exists." }
                    tmp = File.createTempFile("capture-", ".part", folder)
                    temporary = tmp
                    val out = FileOutputStream(tmp)
                    stream = out
                    if (captureFormat == ImageFormat.RAW_SENSOR) {
                        val dngResult = result as? TotalCaptureResult
                            ?: throw IllegalStateException("RAW DNG requires logical-camera capture metadata.")
                        val dng = DngCreator(info, dngResult)
                        creator = dng
                        dng.setOrientation(orientation)
                        dng.writeImage(out, image)
                    } else {
                        val bytes = image.planes[0].buffer
                        while (bytes.hasRemaining()) out.channel.write(bytes)
                    }
                } finally {
                    try { creator?.close() } finally { image.close() }
                }
                checkNotNull(stream).fd.sync()
            } finally {
                stream?.close()
            }
            require(tmp.length() > 0L) { "Empty camera output." }
            require(!output.exists() && tmp.renameTo(output)) { "Cannot commit captured image." }
            temporary = null
            val sidecar = File(folder, "frame-${index+1}.json")
            val record = JSONObject()
                .put("schema", 1)
                .put("file", output.name)
                .put("cameraId", selectedId)
                .put("physicalCameraId", activePhysicalCameraId ?: JSONObject.NULL)
                .put("bracketIndex", index)
                .put("bracketEv", bracketEv.getOrNull(index))
                .put("requestedAwbLock", awbLock)
                .put("requestedAwbMode", awbMode)
                .put("actualAwbMode", result.get(CaptureResult.CONTROL_AWB_MODE))
                .put("awbLocked", result.get(CaptureResult.CONTROL_AWB_LOCK))
                .put("afState", result.get(CaptureResult.CONTROL_AF_STATE))
                .put("videoStabilization", result.get(CaptureResult.CONTROL_VIDEO_STABILIZATION_MODE))
                .put("sensorTimestampNs", result.get(CaptureResult.SENSOR_TIMESTAMP))
                .put("actualExposureNs", result.get(CaptureResult.SENSOR_EXPOSURE_TIME))
                .put("actualIso", result.get(CaptureResult.SENSOR_SENSITIVITY))
                .put("actualAperture", result.get(CaptureResult.LENS_APERTURE)?.toDouble())
                .put("focusDiopters", result.get(CaptureResult.LENS_FOCUS_DISTANCE)?.toDouble())
                .put("requestedIso", if (autoExposure) JSONObject.NULL else sequenceIso[index])
                .put("requestedExposureNs", if (autoExposure) JSONObject.NULL else sequence[index])
                .put("automaticExposure", autoExposure)
                .put("requestedZoom", zoom.toDouble())
                .put("actualCropRegion", result.get(CaptureResult.SCALER_CROP_REGION)?.flattenToString())
                .put("requestedOis", ois)
                .put("actualOisMode", result.get(CaptureResult.LENS_OPTICAL_STABILIZATION_MODE))
                .put("focusDistanceCalibration", info.get(CameraCharacteristics.LENS_INFO_FOCUS_DISTANCE_CALIBRATION))
                .put("lensState", result.get(CaptureResult.LENS_STATE))
                .put("requestedFocusPosition", sequenceFocus?.get(index)?.toDouble())
                .put("focusVerified", sequenceFocus?.let { focusMatches(result,(1f-it[index])*minFocus) })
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
