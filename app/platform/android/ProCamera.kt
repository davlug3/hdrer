package com.hdrer.hdrer_studio

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.*
import android.hardware.camera2.*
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

private const val CAMERA = "hdrer/pro-camera"

class MainActivity : FlutterActivity() {
    private var permission: ((Boolean) -> Unit)? = null
    fun authorize(callback: (Boolean) -> Unit) {
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED)
            return callback(true)
        if (permission != null) return callback(false)
        permission = callback
        requestPermissions(arrayOf(Manifest.permission.CAMERA), 7142)
    }

    override fun onRequestPermissionsResult(code: Int, names: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, names, grants)
        if (code == 7142) {
            val answer = permission
            permission = null
            answer?.invoke(grants.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(CAMERA,
            object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
                override fun create(context: Context, id: Int, args: Any?): PlatformView =
                    RawCamera(this@MainActivity, context,
                        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "$CAMERA/$id"))
            })
    }
}

@Suppress("DEPRECATION")
private class RawCamera(val activity: MainActivity, context: Context, val channel: MethodChannel) :
    PlatformView, TextureView.SurfaceTextureListener {
    private val view = TextureView(context)
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("HDRer RAW").apply { start() }
    private val worker = Handler(thread.looper)
    private val manager = requireNotNull(context.getSystemService(CameraManager::class.java))
    private lateinit var info: CameraCharacteristics
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var reader: ImageReader? = null
    private var surface: Surface? = null
    private var pending: MethodChannel.Result? = null
    private var frame: Image? = null
    private var metadata: TotalCaptureResult? = null
    private var authorized = false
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
    private val saved = mutableListOf<String>()
    private lateinit var folder: File

    override fun getView(): View = view
    override fun dispose() {
        channel.setMethodCallHandler(null)
        shutdown()
    }

    init {
        view.surfaceTextureListener = this
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "close" -> { shutdown(); result.success(null) }
                "start" -> {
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
                            focus = call.argument<Number>("focus")?.let { (1f-it.toFloat())*minFocus }
                            if (call.method == "adjust") {
                                preview()
                                result.success(null)
                            } else {
                                folder = File(call.argument<String>("directory")!!).canonicalFile
                                require(folder.isDirectory && folder.parentFile?.name == "captures" &&
                                    folder.path.startsWith(File(activity.applicationInfo.dataDir).canonicalPath + "/"))
                                val requestedTimes = call.argument<List<Number>>("times")!!.map { it.toLong() }
                                require(requestedTimes.size in 2..7)
                                frame?.close()
                                frame = null
                                metadata = null
                                saved.clear()
                                sequence = requestedTimes
                                orientation = when (rotation) { 90 -> 6; 180 -> 3; 270 -> 8; else -> 1 }
                                if (minFocus > 0f && focus == null) focus = lens
                                pending = result
                                next()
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

    private fun shutdown() {
        if (closed) return
        closed = true
        worker.post {
            pending?.error("closed", "Camera closed.", null)
            pending = null
            frame?.close()
            session?.close()
            device?.close()
            reader?.close()
            surface?.release()
            thread.quitSafely()
        }
    }

    private fun fail(reason: String) {
        main.post { if (!closed) { channel.invokeMethod("failed", reason); shutdown() } }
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
    override fun onSurfaceTextureUpdated(t: SurfaceTexture) {}

    @SuppressLint("MissingPermission")
    private fun openIfReady() {
        val texture = view.surfaceTexture ?: return
        if (closed || !authorized || opening) return
        opening = true
        try {
            val id = manager.cameraIdList.firstOrNull { id ->
                val c = manager.getCameraCharacteristics(id)
                val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
                c.get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK &&
                    CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_RAW in caps &&
                    CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in caps &&
                    c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                        ?.getOutputSizes(ImageFormat.RAW_SENSOR)?.isNotEmpty() == true
            } ?: return fail("A rear camera with manual exposure and RAW capture is required. You can still import files.")
            info = manager.getCameraCharacteristics(id)
            sensorAngle = info.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 0
            minFocus = info.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
            val map = info.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)!!
            val size = map.getOutputSizes(ImageFormat.RAW_SENSOR).maxByOrNull { it.width.toLong()*it.height }!!
            val outputs = map.getOutputSizes(SurfaceTexture::class.java)
            val previewSize = outputs.filter { it.width <= 1920 && it.height <= 1080 }
                .minByOrNull { kotlin.math.abs(it.width.toDouble()/it.height-size.width.toDouble()/size.height) +
                    kotlin.math.abs(it.width-1280)*0.00001 } ?: outputs.last()
            previewW = previewSize.width
            previewH = previewSize.height
            texture.setDefaultBufferSize(previewW,previewH)
            transform()
            surface = Surface(texture)
            reader = ImageReader.newInstance(size.width,size.height,ImageFormat.RAW_SENSOR,2).also {
                it.setOnImageAvailableListener({ source ->
                    if (!closed) try {
                        val image = source.acquireNextImage() ?: return@setOnImageAvailableListener
                        if (pending == null || sequence.isEmpty() || saved.size >= sequence.size) {
                            image.close()
                        } else if (frame != null) {
                            image.close()
                            fail("Unexpected RAW frame.")
                        } else { frame = image; savePair() }
                    } catch (e: Exception) { fail(e.message ?: "Cannot read RAW frame.") }
                }, worker)
            }
            manager.openCamera(id,object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (closed) { camera.close(); return }
                    device = camera
                    try {
                        camera.createCaptureSession(listOf(surface!!,reader!!.surface),
                            object : CameraCaptureSession.StateCallback() {
                                override fun onConfigureFailed(s: CameraCaptureSession) = fail("RAW preview unsupported.")
                                override fun onConfigured(s: CameraCaptureSession) {
                                    if (closed) { s.close(); return }
                                    session = s
                                    try {
                                        val gain = info.get(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE)!!
                                        val time = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!
                                        val maximum = minOf(time.upper, info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!)
                                        pending?.success(mapOf("minIso" to gain.lower, "maxIso" to gain.upper,
                                            "minNs" to time.lower, "maxNs" to maximum, "maxFrames" to 7,
                                            "focus" to (minFocus > 0f), "camera" to "${size.width} × ${size.height}"))
                                        pending = null
                                    } catch (e: Exception) { fail("Manual ranges unavailable.") }
                                }
                            },worker)
                    } catch (e: Exception) { fail(e.message ?: "Could not create RAW session.") }
                }
                override fun onDisconnected(camera: CameraDevice) { camera.close(); fail("Camera disconnected.") }
                override fun onError(camera: CameraDevice, error: Int) { camera.close(); fail("Camera error $error") }
            },worker)
        } catch (e: Exception) { fail(e.message ?: "Camera unavailable.") }
    }

    private fun request(time: Long, still: Boolean): CaptureRequest {
        val kind = if (still) CameraDevice.TEMPLATE_STILL_CAPTURE else CameraDevice.TEMPLATE_PREVIEW
        return device!!.createCaptureRequest(kind).apply {
            addTarget(if (still) reader!!.surface else surface!!)
            set(CaptureRequest.CONTROL_AE_MODE,CaptureRequest.CONTROL_AE_MODE_OFF)
            set(CaptureRequest.SENSOR_EXPOSURE_TIME,time)
            set(CaptureRequest.SENSOR_SENSITIVITY,iso)
            val maxDuration = info.get(CameraCharacteristics.SENSOR_INFO_MAX_FRAME_DURATION)!!
            set(CaptureRequest.SENSOR_FRAME_DURATION,minOf(maxDuration,maxOf(time,33333333L)))
            focus?.let {
                set(CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_OFF)
                set(CaptureRequest.LENS_FOCUS_DISTANCE,it)
            }
        }.build()
    }

    private fun preview() {
        val minimum = info.get(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE)!!.lower
        session!!.setRepeatingRequest(request(shutter.coerceAtMost(maxOf(minimum,100000000L)),false),
            object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(s: CameraCaptureSession, r: CaptureRequest, data: TotalCaptureResult) {
                    lens = data.get(CaptureResult.LENS_FOCUS_DISTANCE)
                }
            },worker)
    }

    private fun next() {
        if (closed) return
        session!!.capture(request(sequence[saved.size],true),object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureFailed(s: CameraCaptureSession,r: CaptureRequest,f: CaptureFailure) =
                fail("Exposure failed. Check saved captures.")
            override fun onCaptureCompleted(s: CameraCaptureSession,r: CaptureRequest,data: TotalCaptureResult) {
                if (!closed) { metadata = data; savePair() }
            }
        },worker)
    }

    private fun savePair() {
        val image = frame ?: return
        val result = metadata ?: return
        frame = null
        metadata = null
        val output = File(folder, "frame-${saved.size+1}.dng")
        val tmp = File(folder, "frame.part")
        try {
            image.use {
                require(result.get(CaptureResult.SENSOR_TIMESTAMP) == image.timestamp) { "RAW timestamp mismatch." }
                require(tmp.createNewFile() && !output.exists())
                DngCreator(info,result).use { dng ->
                    dng.setOrientation(orientation)
                    FileOutputStream(tmp).use { stream -> dng.writeImage(stream,image); stream.fd.sync() }
                }
                require(tmp.renameTo(output))
            }
            require(output.exists() && output.length() > 0L) { "Empty DNG output." }
            saved.add(output.canonicalPath)
            if (saved.size == sequence.size) {
                pending?.success(saved.toList())
                pending = null
            } else next()
        } catch (e: Exception) { tmp.delete(); fail(e.message ?: "Cannot save RAW exposure.") }
    }
}
