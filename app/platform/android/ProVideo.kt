package com.hdrer.hdrer_studio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.hardware.camera2.*
import android.media.*
import android.os.*
import android.util.Range
import android.util.Size
import android.view.*
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import java.io.File
import org.json.JSONObject

/** Separate Camera2 recording session; no RAW surfaces or image processing. */
@Suppress("DEPRECATION")
internal class VideoCamera(
    private val activity: MainActivity,
    context: Context,
    private val channel: MethodChannel
) : PlatformView, TextureView.SurfaceTextureListener {
    private data class Profile(
        val id: String, val camera: String, val width: Int, val height: Int,
        val fps: Int, val codec: Int, val mime: String, val bitrate: Int,
        val audioRate: Int, val audioChannels: Int, val audioBitrate: Int,
        val stabilization: Boolean, val sensorAngle: Int
    ) {
        fun map(): Map<String, Any> = mapOf(
            "id" to id, "camera" to camera, "label" to "$camera · ${width}×$height · $fps fps",
            "width" to width, "height" to height, "fps" to fps,
            "codec" to if (mime == "video/hevc") "hevc" else "h264",
            "bitrate" to bitrate, "audio" to (audioRate > 0 && audioChannels > 0 && audioBitrate > 0),
            "stabilization" to stabilization, "container" to "mp4"
        )
    }
    private val manager = context.getSystemService(CameraManager::class.java)!!
    private val view = TextureView(context)
    private val scopeSampler = PreviewScopeSampler(view)
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("HDRer video").apply { start() }
    private val worker = Handler(thread.looper)
    private var profiles = emptyList<Profile>()
    private var chosen: Profile? = null
    private var openReply: MethodChannel.Result? = null
    private var startReply: MethodChannel.Result? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var preview: Surface? = null
    private var recorder: MediaRecorder? = null
    private var partial: File? = null
    private var finalFile: File? = null
    private var recording = false
    private var opening = false
    private var authorized = false
    private var audio = false
    private var stabilized = false
    private var manualIso: Int? = null
    private var manualNs: Long? = null
    private var bufferSize: Size? = null
    @Volatile private var closed = false

    init {
        view.surfaceTextureListener = this
        channel.setMethodCallHandler { call, reply ->
            if (closed) {
                if (call.method == "close") reply.success(null) else reply.error("closed","Video camera closed.",null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "monitor" -> reply.success(scopeSampler.read(call.argument<Boolean>("sample") == true))
                "profiles" -> worker.post {
                    try {
                        profiles = discover()
                        reply.success(profiles.map { it.map() })
                    } catch (e: Exception) { reply.error("profiles", e.message, null) }
                }
                "open" -> {
                    val id = call.argument<String>("id")
                    worker.post {
                        if (closed || chosen != null || openReply != null) {
                            reply.error("busy", "Video camera already opening.", null); return@post
                        }
                        val p = profiles.firstOrNull { it.id == id }
                        if (p == null) { reply.error("profile", "Choose an advertised profile.", null); return@post }
                        chosen = p
                        openReply = reply
                        main.post {
                            activity.authorize { ok ->
                                worker.post {
                                    if (closed) return@post
                                    if (!ok) fail("Camera permission denied.")
                                    else { authorized = true; openIfReady() }
                                }
                            }
                        }
                    }
                }
                "start" -> {
                    val path = call.argument<String>("path")
                    val wantsAudio = call.argument<Boolean>("audio") == true
                    val requestedCodec = call.argument<String>("codec")
                    val wantsStabilization = call.argument<Boolean>("stabilization") == true
                    val rotation = activity.windowManager.defaultDisplay.rotation
                    val begin: (Boolean) -> Unit = { granted ->
                        worker.post {
                            if (!granted) reply.error("audio", "Microphone permission denied; recording not started.", null)
                            else if (requestedCodec != chosen?.map()?.get("codec")) reply.error("codec","Select the codec from the opened profile.",null)
                            else start(path, wantsAudio, wantsStabilization, rotation, reply)
                        }
                    }
                    if (wantsAudio) activity.authorizeAudio(begin) else begin(true)
                }
                "stop" -> worker.post {
                    if (!recording) reply.error("state", "Not recording.", null)
                    else finish(reply, reopen = false)
                }
                "adjust" -> worker.post {
                    try {
                        val p = requireNotNull(chosen)
                        val cam = requireNotNull(device)
                        val s = requireNotNull(session)
                        require(!recording && startReply == null)
                        val gain = call.argument<Number>("iso")?.toInt()
                        val time = call.argument<Number>("ns")?.toLong()
                        require((gain == null) == (time == null))
                        if (gain != null && time != null) {
                            val limits = manualLimits(p)
                            require(limits.isNotEmpty() && gain in (limits["minIso"]!!.toInt()..limits["maxIso"]!!.toInt()) &&
                                time in (limits["minNs"]!!.toLong()..limits["maxNs"]!!.toLong())) { "Manual exposure outside video frame budget." }
                        }
                        val oldIso = manualIso; val oldNs = manualNs
                        manualIso = gain; manualNs = time
                        try {
                            val b = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                            b.addTarget(preview!!); request(b,p)
                            s.setRepeatingRequest(b.build(),null,worker)
                        } catch (e: Exception) { manualIso = oldIso; manualNs = oldNs; throw e }
                        reply.success(null)
                    } catch (e: Exception) { reply.error("exposure", e.message, null) }
                }
                "metrics" -> worker.post {
                    try {
                        val values = mutableMapOf<String,Any>()
                        partial?.parentFile?.let { values["storageBytes"] = it.usableSpace }
                        if (recording && audio) {
                            recorder?.let { values["audioLevel"] = (it.maxAmplitude / 32767.0).coerceIn(0.0,1.0) }
                            values["audioKind"] = "peak"
                        }
                        reply.success(values)
                    } catch (e: Exception) { reply.error("metrics",e.message,null) }
                }
                "close" -> worker.post { closeOnWorker(); reply.success(null) }
                else -> reply.notImplemented()
            }
        }
    }

    private fun discover(): List<Profile> {
        val results = mutableListOf<Profile>()
        val codecs = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        val qualities = intArrayOf(CamcorderProfile.QUALITY_LOW, CamcorderProfile.QUALITY_480P,
            CamcorderProfile.QUALITY_720P, CamcorderProfile.QUALITY_1080P,
            CamcorderProfile.QUALITY_2160P, CamcorderProfile.QUALITY_HIGH)
        for (id in manager.cameraIdList) {
            val numeric = id.toIntOrNull() ?: continue
            val info = manager.getCameraCharacteristics(id)
            if (info.get(CameraCharacteristics.LENS_FACING) != CameraCharacteristics.LENS_FACING_BACK) continue
            val streams = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: continue
            val sizes = streams.getOutputSizes(MediaRecorder::class.java) ?: continue
            val ranges = info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES) ?: continue
            val stabilization = CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_ON in
                (info.get(CameraCharacteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES) ?: intArrayOf())
            for (quality in qualities) {
                if (!CamcorderProfile.hasProfile(numeric, quality)) continue
                val p = CamcorderProfile.get(numeric, quality) ?: continue
                val size = Size(p.videoFrameWidth, p.videoFrameHeight)
                if (p.fileFormat != MediaRecorder.OutputFormat.MPEG_4 || size !in sizes ||
                    p.videoFrameRate <= 0 || Range(p.videoFrameRate, p.videoFrameRate) !in ranges || p.videoBitRate <= 0) continue
                val minDuration = streams.getOutputMinFrameDuration(MediaRecorder::class.java, size)
                if (minDuration > 0 && minDuration > 1_000_000_000L / p.videoFrameRate + 1000) continue
                for ((codec,mime) in listOf(MediaRecorder.VideoEncoder.H264 to "video/avc",
                    MediaRecorder.VideoEncoder.HEVC to "video/hevc")) {
                    val format = MediaFormat.createVideoFormat(mime, size.width, size.height).apply {
                        setInteger(MediaFormat.KEY_FRAME_RATE, p.videoFrameRate)
                        setInteger(MediaFormat.KEY_BIT_RATE, p.videoBitRate)
                        setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    }
                    if (codecs.findEncoderForFormat(format) == null) continue
                    val key = "$id:${size.width}:${size.height}:${p.videoFrameRate}:$mime:${p.videoBitRate}"
                    if (results.any { it.id == key }) continue
                    val aac = p.audioCodec == MediaRecorder.AudioEncoder.AAC
                    results.add(Profile(key, id, size.width, size.height, p.videoFrameRate,
                        codec, mime, p.videoBitRate, if (aac) p.audioSampleRate else 0,
                        if (aac) p.audioChannels else 0, if (aac) p.audioBitRate else 0,
                        stabilization, info.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0))
                }
            }
        }
        return results.sortedWith(compareByDescending<Profile> { it.width.toLong()*it.height }.thenByDescending { it.fps })
    }

    @SuppressLint("MissingPermission")
    private fun openIfReady() {
        val p = chosen ?: return
        val texture = view.surfaceTexture ?: return
        if (closed || opening || !authorized) return
        opening = true
        try {
            val sizes = manager.getCameraCharacteristics(p.camera)
                .get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)!!
                .getOutputSizes(SurfaceTexture::class.java)
            val ratio = p.width.toDouble()/p.height
            val buffer = sizes.filter { it.width <= 1920 && it.height <= 1080 }
                .minByOrNull { kotlin.math.abs(it.width.toDouble()/it.height-ratio) * 10000 + kotlin.math.abs(it.width-1280) }
                ?: sizes.first()
            bufferSize = buffer
            texture.setDefaultBufferSize(buffer.width,buffer.height)
            main.post { transform() }
            preview = Surface(texture)
            manager.openCamera(p.camera, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (closed) { camera.close(); return }
                    device = camera
                    previewSession()
                }
                override fun onDisconnected(camera: CameraDevice) { camera.close(); fail("Camera disconnected.") }
                override fun onError(camera: CameraDevice, error: Int) { camera.close(); fail("Camera error $error.") }
            }, worker)
        } catch (e: Exception) { fail(e.message ?: "Cannot open video camera.") }
    }

    private fun manualLimits(p: Profile): Map<String,Number> {
        val c = manager.getCameraCharacteristics(p.camera)
        if (CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR !in
            (c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()) ||
            CaptureRequest.CONTROL_AE_MODE_OFF !in (c.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_MODES) ?: intArrayOf())) return emptyMap()
        val iso = c.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE) ?: return emptyMap()
        val ns = c.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE) ?: return emptyMap()
        val maxFrame = c.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION) ?: return emptyMap()
        val frameNs = 1_000_000_000L/p.fps
        val maxNs = minOf(ns.upper, frameNs, maxFrame)
        if (maxNs < ns.lower || frameNs > maxFrame) return emptyMap()
        return mapOf("minIso" to iso.lower, "maxIso" to iso.upper, "minNs" to ns.lower, "maxNs" to maxNs)
    }

    private fun request(builder: CaptureRequest.Builder, p: Profile) {
        builder.set(CaptureRequest.CONTROL_MODE, CaptureRequest.CONTROL_MODE_AUTO)
        builder.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, Range(p.fps,p.fps))
        val gain = manualIso; val time = manualNs
        if (gain != null && time != null) {
            builder.set(CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_OFF)
            builder.set(CaptureRequest.SENSOR_SENSITIVITY,gain)
            builder.set(CaptureRequest.SENSOR_EXPOSURE_TIME,time)
            builder.set(CaptureRequest.SENSOR_FRAME_DURATION,1_000_000_000L/p.fps)
        } else builder.set(CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_ON)
        val info = manager.getCameraCharacteristics(p.camera)
        if (CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO in
            (info.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()))
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
        if (p.stabilization) builder.set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE,
            if (stabilized) CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_ON else CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
    }

    private fun previewSession() {
        if (closed) return
        val p = chosen ?: return
        val cam = device ?: return fail("No camera.")
        val surface = preview ?: return fail("No preview.")
        try {
            session?.close()
            cam.createCaptureSession(listOf(surface), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    if (closed) { s.close(); return }
                    session = s
                    try {
                        val b = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                        b.addTarget(surface); request(b,p)
                        s.setRepeatingRequest(b.build(),null,worker)
                        openReply?.success(p.map() + manualLimits(p))
                        openReply = null
                    } catch (e: Exception) { fail(e.message ?: "Video preview failed.") }
                }
                override fun onConfigureFailed(s: CameraCaptureSession) { s.close(); fail("Video preview combination unsupported.") }
            },worker)
        } catch (e: Exception) { fail(e.message ?: "Video preview failed.") }
    }

    private fun start(path: String?, wantsAudio: Boolean, wantsStabilization: Boolean,
                      rotation: Int, reply: MethodChannel.Result) {
        val p = chosen
        val cam = device
        if (closed || p == null || cam == null || session == null || recording || startReply != null) {
            reply.error("state", "Video preview is not ready.", null); return
        }
        try {
            require(path != null)
            require(!wantsAudio || (p.audioRate > 0 && p.audioChannels > 0 && p.audioBitrate > 0 &&
                activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED))
            require(!wantsStabilization || p.stabilization)
            val target = File(path).canonicalFile
            val folder = requireNotNull(target.parentFile)
            require(target.name == "video.mp4" && folder.isDirectory && folder.name.startsWith("clip-") &&
                folder.parentFile?.name == "videos" &&
                folder.path.startsWith(File(activity.applicationInfo.dataDir).canonicalPath + "/") && !target.exists())
            val tmp = File(folder,"recording.part.mp4")
            require(!tmp.exists())
            finalFile = target; partial = tmp
            require(tmp.createNewFile())
            audio = wantsAudio; stabilized = wantsStabilization
            val r = MediaRecorder()
            recorder = r
            if (audio) r.setAudioSource(MediaRecorder.AudioSource.MIC)
            r.setVideoSource(MediaRecorder.VideoSource.SURFACE)
            r.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            r.setVideoEncoder(p.codec)
            r.setVideoSize(p.width,p.height)
            r.setVideoFrameRate(p.fps)
            r.setVideoEncodingBitRate(p.bitrate)
            if (audio) {
                r.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                r.setAudioSamplingRate(p.audioRate)
                r.setAudioChannels(p.audioChannels)
                r.setAudioEncodingBitRate(p.audioBitrate)
            }
            r.setOrientationHint((p.sensorAngle-rotation*90+360)%360)
            r.setOutputFile(tmp.path)
            r.setOnErrorListener { _, what, extra -> worker.post { fail("Recorder error $what/$extra.") } }
            r.prepare()
            val surface = preview!!
            val recordSurface = r.surface
            session?.close(); session = null
            startReply = reply
            cam.createCaptureSession(listOf(surface,recordSurface),object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    if (closed) { s.close(); return }
                    session = s
                    try {
                        val b = cam.createCaptureRequest(CameraDevice.TEMPLATE_RECORD)
                        b.addTarget(surface); b.addTarget(recordSurface); request(b,p)
                        s.setRepeatingRequest(b.build(),null,worker)
                        r.start()
                        recording = true
                        startReply?.success(null); startReply = null
                    } catch (e: Exception) { fail(e.message ?: "Recording start failed.") }
                }
                override fun onConfigureFailed(s: CameraCaptureSession) {
                    s.close(); fail("Encoder and camera stream combination rejected.")
                }
            },worker)
        } catch (e: Exception) {
            if (startReply != null) fail(e.message ?: "Recording configuration failed.")
            else { recorder?.release(); recorder = null; reply.error("configuration", e.message, null) }
        }
    }

    private fun verify(file: File, p: Profile): JSONObject {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            val tracks = (0 until extractor.trackCount).map { extractor.getTrackFormat(it) }
            val video = tracks.firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }
                ?: error("No video track.")
            require(video.getString(MediaFormat.KEY_MIME) == p.mime &&
                video.getInteger(MediaFormat.KEY_WIDTH) == p.width &&
                video.getInteger(MediaFormat.KEY_HEIGHT) == p.height) { "Recorded codec or size differs from selection." }
            val hasAudio = tracks.any { it.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
            require(hasAudio == audio) { "Recorded audio differs from selection." }
            val duration = if (video.containsKey(MediaFormat.KEY_DURATION)) video.getLong(MediaFormat.KEY_DURATION) else 0
            require(duration > 0 && file.length() > 0) { "Incomplete video." }
            return JSONObject().put("schema",1).put("codec",p.mime).put("width",p.width).put("height",p.height)
                .put("requestedFps",p.fps).put("requestedBitrate",p.bitrate)
                .put("requestedIso",manualIso ?: JSONObject.NULL).put("requestedExposureNs",manualNs ?: JSONObject.NULL).put("audio",hasAudio)
                .put("reportedFps", if (video.containsKey(MediaFormat.KEY_FRAME_RATE)) video.getInteger(MediaFormat.KEY_FRAME_RATE) else JSONObject.NULL)
                .put("durationUs",duration).put("camera",p.camera).put("stabilizationRequested",stabilized)
        } finally { extractor.release() }
    }

    private fun finish(reply: MethodChannel.Result?, reopen: Boolean) {
        val r = recorder
        recording = false
        var failure: String? = null
        var target: String? = null
        try {
            session?.stopRepeating()
            r?.stop()
            val tmp = partial ?: error("Missing recording.")
            val file = finalFile ?: error("Missing destination.")
            val meta = verify(tmp,chosen!!)
            require(!file.exists() && tmp.renameTo(file))
            val sidecar = File(file.parentFile,"video.json")
            require(sidecar.createNewFile())
            sidecar.outputStream().use { it.write(meta.toString().toByteArray(Charsets.UTF_8)) }
            target = file.canonicalPath
        } catch (e: Exception) { failure = e.message ?: "Recording could not be verified; partial file retained." }
        finally { session?.close(); session = null; r?.release(); recorder = null }
        if (failure != null) reply?.error("finish",failure,null)
        else reply?.success(target)
        if (reopen && !closed) previewSession()
    }

    private fun fail(message: String) {
        openReply?.error("camera",message,null); openReply = null
        startReply?.error("camera",message,null); startReply = null
        main.post { channel.invokeMethod("failed",message) }
        closeOnWorker()
    }
    private fun closeOnWorker() {
        if (closed) return
        closed = true
        if (recording) finish(null,false)
        openReply?.error("closed","Video camera closed.",null); openReply = null
        startReply?.error("closed","Video camera closed.",null); startReply = null
        session?.close(); session = null
        recorder?.release(); recorder = null
        device?.close(); device = null
        preview?.release(); preview = null
        thread.quitSafely()
    }
    override fun getView(): View = view
    override fun dispose() { channel.setMethodCallHandler(null); worker.post { closeOnWorker() } }
    override fun onSurfaceTextureAvailable(t: SurfaceTexture,w: Int,h: Int) { worker.post { openIfReady() } }
    private fun transform() {
        val p = chosen ?: return
        val buffer = bufferSize ?: return
        val w = view.width.toFloat(); val h = view.height.toFloat()
        if (w <= 0 || h <= 0) return
        val turn = -90f*activity.windowManager.defaultDisplay.rotation
        val side = (p.sensorAngle-activity.windowManager.defaultDisplay.rotation*90+360)%180 != 0
        val ratio = if (side) buffer.height.toFloat()/buffer.width else buffer.width.toFloat()/buffer.height
        val fit = minOf(w/ratio,h)
        view.setTransform(Matrix().apply {
            postRotate(turn,w/2,h/2)
            val sideways = turn%180 != 0f
            postScale(fit*ratio/(if (sideways) h else w),fit/(if (sideways) w else h),w/2,h/2)
        })
    }
    override fun onSurfaceTextureSizeChanged(t: SurfaceTexture,w: Int,h: Int) { transform() }
    override fun onSurfaceTextureUpdated(t: SurfaceTexture) { scopeSampler.updated() }
    override fun onSurfaceTextureDestroyed(t: SurfaceTexture): Boolean {
        worker.post { closeOnWorker() }; return true
    }
}

internal class VideoReviewView(private val context: Context, private val channel: MethodChannel) : PlatformView {
    private val player = android.widget.VideoView(context)
    private var pending: MethodChannel.Result? = null
    private var prepared = false
    private var closed = false
    private var failure: String? = null
    init {
        player.setOnPreparedListener {
            if (!closed) { prepared = true; pending?.success(null); pending = null }
        }
        player.setOnErrorListener { _, what, extra ->
            failure = "Video decoder error $what/$extra."
            pending?.error("decode",failure,null); pending = null
            true
        }
        channel.setMethodCallHandler { call, reply ->
            try {
                when (call.method) {
                    "open" -> {
                        require(!closed && pending == null && !prepared)
                        val file = File(call.argument<String>("path")!!).canonicalFile
                        require(file.isFile && file.length() > 0 && (file.extension == "mp4" || file.extension == "mov") &&
                            file.parentFile?.name?.startsWith("clip-") == true &&
                            file.parentFile?.parentFile?.name == "videos" &&
                            file.path.startsWith(File(context.applicationInfo.dataDir).canonicalPath + "/"))
                        pending = reply
                        player.setVideoPath(file.path)
                    }
                    "state" -> {
                        failure?.let { error(it) }
                        reply.success(mapOf("duration" to maxOf(0,player.duration), "position" to maxOf(0,player.currentPosition),
                            "playing" to player.isPlaying))
                    }
                    "play" -> { require(prepared); player.start(); reply.success(null) }
                    "pause" -> { if (prepared) player.pause(); reply.success(null) }
                    "seek" -> { require(prepared); player.seekTo((call.argument<Number>("position")?.toInt() ?: 0).coerceIn(0,maxOf(0,player.duration))); reply.success(null) }
                    "close" -> { close(); reply.success(null) }
                    else -> reply.notImplemented()
                }
            } catch (e: Exception) {
                if (pending === reply) pending = null
                reply.error("review",e.message,null)
            }
        }
    }
    private fun close() {
        if (closed) return
        closed = true
        pending?.error("closed","Review closed.",null); pending = null
        player.stopPlayback()
    }
    override fun getView(): View = player
    override fun dispose() { close(); channel.setMethodCallHandler(null) }
}
