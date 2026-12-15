"""Configure Flutter-generated Android and iOS runners; never overwrite user projects."""
from pathlib import Path
import sys

app = Path(__file__).resolve().parents[1]
platform = sys.argv[1]
if platform == "android":
    android = app / "android/app"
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
        gradle.write_text(s)
    dest = android / "src/main/cpp"
    dest.mkdir(parents=True, exist_ok=True)
    # cpp -> main -> src -> app -> android -> app -> repository
    template = (app / "platform/android/CMakeLists.txt").read_text()
    (dest / "CMakeLists.txt").write_text(template.replace("../../../../../core", "../../../../../../core"))
elif platform == "ios":
    # CocoaPods owns Xcode integration, including direct C ABI symbol retention.
    runner = app / "ios"
    podfile = runner / "Podfile"
    s = podfile.read_text()
    if "pod 'HDRerCore'" not in s:
        target = "target 'Runner' do"
        assert target in s
        s = s.replace(target, target + "\n  pod 'HDRerCore', :path => '../..'", 1)
    import re
    s = re.sub(r"(?m)^#?\s*platform :ios,.*$", "platform :ios, '16.0'", s)
    if "platform :ios," not in s:
        s = "platform :ios, '16.0'\n" + s
    podfile.write_text(s)
    # Flutter's Runner must link and export these C ABI functions even when
    # no Swift/Objective-C source references them.
    symbols = ["create_grouped", "create_rotational", "create_calibrated",
               "create_stack", "completed", "run", "reset"]
    symbols = ["hdrer_project_" + x for x in symbols] + ["hdrer_analyze_paths", "hdrer_raw_version_v1"]
    flags = " ".join("-Wl,-u,_" + x + " -Wl,-exported_symbol,_" + x for x in symbols)
    for xcconfig in (runner / "Flutter").glob("*.xcconfig"):
        if xcconfig.name == "Generated.xcconfig":
            continue
        contents = xcconfig.read_text()
        if "// HDRer FFI exports" not in contents:
            xcconfig.write_text(contents + "\n// HDRer FFI exports\nOTHER_LDFLAGS = $(inherited) " + flags + "\n")

else:
    raise SystemExit("Usage: configure.py android|ios")
