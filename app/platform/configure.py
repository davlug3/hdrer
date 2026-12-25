"""Configure Flutter-generated Android and iOS runners; never overwrite user projects."""
from pathlib import Path
import sys
import re
import plistlib
import os

app = Path(__file__).resolve().parents[1]
platform = sys.argv[1]
if platform == "android":
    android = app / "android/app"
    manifest = android / "src/main/AndroidManifest.xml"
    xml = manifest.read_text()
    if 'android.permission.CAMERA' not in xml:
        assert '<application' in xml
        xml = xml.replace('<application', """<uses-permission android:name="android.permission.CAMERA" />
    <uses-feature android:name="android.hardware.camera" android:required="false" />
    <uses-feature android:name="android.hardware.camera.autofocus" android:required="false" />
    <application""", 1)
    if 'android.permission.RECORD_AUDIO' not in xml:
        xml = xml.replace('<application', '<uses-permission android:name="android.permission.RECORD_AUDIO" />\n    <uses-feature android:name="android.hardware.microphone" android:required="false" />\n    <application', 1)
    # The service starts only from an explicit render action, and stops when
    # the checkpoint pipeline returns. API 35+ uses mediaProcessing.
    for permission in ("FOREGROUND_SERVICE", "FOREGROUND_SERVICE_DATA_SYNC",
                       "FOREGROUND_SERVICE_MEDIA_PROCESSING", "WAKE_LOCK",
                       "POST_NOTIFICATIONS"):
        if f'android.permission.{permission}"' not in xml:
            xml = xml.replace('<application', f'<uses-permission android:name="android.permission.{permission}" />\n    <application', 1)
    if 'android:name=".RenderForegroundService"' not in xml:
        xml = xml.replace('</application>', """    <service android:name=".RenderForegroundService"
            android:exported="false" android:stopWithTask="false"
            android:foregroundServiceType="dataSync|mediaProcessing" />
    </application>""", 1)
    if os.environ.get('HDRER_ANDROID_RELEASE') == '1':
        xml = xml.replace('android:label="hdrer_studio"', 'android:label="HDRer"')
    manifest.write_text(xml)
    activity, = (android / "src/main/kotlin").rglob("MainActivity.kt")
    source = activity.read_text()
    camera = (app / "platform/android/ProCamera.kt").read_text()
    if "private const val CAMERA" not in source:
        assert re.search(r"class MainActivity\s*:\s*FlutterActivity\(\)\s*(?:\{\s*\})?\s*$", source), "Expected a generated Flutter activity"
        assert source.splitlines()[0].strip() == camera.splitlines()[0].strip()
        activity.write_text(camera)
    elif "RenderBackground.attach" not in source:
        raise RuntimeError("MainActivity is missing the background-render bridge; merge the updated template before building.")
    if activity.read_text() != camera:
        raise RuntimeError("Android camera sources differ. Sync MainActivity.kt with platform/android/ProCamera.kt before building.")
    (activity.parent / "RenderForegroundService.kt").write_text((app / "platform/android/RenderForegroundService.kt").read_text())
    (activity.parent / "ProVideo.kt").write_text((app / "platform/android/ProVideo.kt").read_text())
    notices = android / "src/main/assets/LibRaw"
    notices.mkdir(parents=True, exist_ok=True)
    for name in ("COPYRIGHT", "LICENSE.CDDL", "LICENSE.LGPL"):
        source = app.parent / "mobile/vendor/libraw-src" / name
        (notices / name).write_bytes(source.read_bytes())
    gradle = android / "build.gradle.kts"
    s = gradle.read_text()
    marker = "// HDRer native integration"
    if marker not in s:
        assert "android {" in s and "defaultConfig {" in s
        s = s.replace("android {", """android {
    // HDRer native integration
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" }
    }""", 1)
        s = s.replace("defaultConfig {", """defaultConfig {
        ndk { abiFilters += "arm64-v8a" }
        externalNativeBuild {
            cmake {
                arguments += listOf("-DOpenCV_DIR=${rootProject.projectDir.parentFile.parentFile}/mobile/vendor/android/OpenCV-android-sdk/sdk/native/jni", "-DANDROID_STL=c++_shared")
            }
        }""", 1)
        s = s.replace("minSdk = flutter.minSdkVersion", "minSdk = 26")
        s = s.replace("ndkVersion = flutter.ndkVersion", 'ndkVersion = "27.2.12479018"')
    if os.environ.get('HDRER_ANDROID_RELEASE') == '1':
        s = re.sub(r'applicationId\s*=\s*"com\.hdrer\.hdrer_studio(?:\.release)?"',
                   'applicationId = "com.hdrer.hdrer_studio.release"', s)
        assert 'applicationId = "com.hdrer.hdrer_studio.release"' in s
    gradle.write_text(s)
    dest = android / "src/main/cpp"
    dest.mkdir(parents=True, exist_ok=True)
    # cpp -> main -> src -> app -> android -> app -> repository
    template = (app / "platform/android/CMakeLists.txt").read_text()
    (dest / "CMakeLists.txt").write_text(template.replace("../../../../../core", "../../../../../../core"))
elif platform == "ios":
    # CocoaPods owns Xcode integration, including direct C ABI symbol retention.
    runner = app / "ios"
    info = runner / "Runner/Info.plist"
    settings = plistlib.loads(info.read_bytes())
    settings["NSCameraUsageDescription"] = "Capture photos, exposure brackets and local videos."
    settings["NSMicrophoneUsageDescription"] = "Record microphone audio in videos when you enable audio."
    info.write_bytes(plistlib.dumps(settings, sort_keys=False))
    delegate = runner / "Runner/AppDelegate.swift"
    source = delegate.read_text()
    if "ProCameraFactory.install(" not in source:
        registration = re.search(r"GeneratedPluginRegistrant\.register\(with:\s*([\w.]+)\)", source)
        assert registration, "Missing Flutter plugin registry"
        call = registration.group(0)
        source = source.replace(call, call + "\n    ProCameraFactory.install(" + registration.group(1) + ")", 1)
        camera = (app / "platform/ios/ProCamera.swift").read_text()
        video = (app / "platform/ios/ProVideo.swift").read_text()
        delegate.write_text(source + "\n" + camera + "\n" + video)
    elif "final class ProVideoFactory" not in source:
        # Upgrade the generated legacy camera bridge without replacing user code.
        anchor = 'registrar.register(ProCameraFactory(registrar.messenger()), withId: proCameraID)'
        assert anchor in source, "Missing legacy camera factory"
        source = source.replace(anchor, anchor + '\n        registrar.register(ProVideoFactory(registrar.messenger()), withId: "hdrer/pro-video")\n        registrar.register(VideoReviewFactory(registrar.messenger()), withId: "hdrer/video-review")', 1)
        delegate.write_text(source + "\n" + (app / "platform/ios/ProVideo.swift").read_text())
    podfile = runner / "Podfile"
    s = podfile.read_text()
    if "pod 'HDRerCore'" not in s:
        target = "target 'Runner' do"
        assert target in s
        s = s.replace(target, target + "\n  pod 'HDRerCore', :path => '../..'", 1)
    s = re.sub(r"(?m)^#?\s*platform :ios,.*$", "platform :ios, '16.0'", s)
    if "platform :ios," not in s:
        s = "platform :ios, '16.0'\n" + s
    podfile.write_text(s)
    # Flutter's Runner must link and export these C ABI functions even when
    # no Swift/Objective-C source references them.
    symbols = [
        "hdrer_core_abi_version",
        "hdrer_project_create_error_v1",
        "hdrer_project_create_grouped",
        "hdrer_project_create_rotational",
        "hdrer_project_create_calibrated",
        "hdrer_project_create_stack",
        "hdrer_project_create_shared_v1",
        "hdrer_project_completed",
        "hdrer_project_run",
        "hdrer_project_reset",
        "hdrer_project_compact_v1",
        "hdrer_storage_clone_v1",
        "hdrer_storage_usage_v1",
        "hdrer_analysis_error_v1",
        "hdrer_analyze_paths",
        "hdrer_raw_version_v1",
        "hdrer_raw_preview_v1",
        "hdrer_editor_v1",
        "hdrer_project_export_v1",
        "hdrer_project_export_v2",
        "hdrer_project_view_v1",
        "hdrer_project_view_v2",
        "hdrer_project_view_v3",
        "hdrer_project_gpu_proof_v1",
        "hdrer_project_inspect_v1",
        "hdrer_project_source_info_v1",
    ]
    flags = " ".join("-Wl,-u,_" + x + " -Wl,-exported_symbol,_" + x for x in symbols)
    for xcconfig in (runner / "Flutter").glob("*.xcconfig"):
        if xcconfig.name == "Generated.xcconfig":
            continue
        contents = xcconfig.read_text()
        if "// HDRer FFI exports" not in contents:
            xcconfig.write_text(contents + "\n// HDRer FFI exports\nOTHER_LDFLAGS = $(inherited) " + flags + "\n")

else:
    raise SystemExit("Usage: configure.py android|ios")
