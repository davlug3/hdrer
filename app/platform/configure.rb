#!/usr/bin/env ruby
# Configure Flutter-generated Android/iOS runners without a Python runtime.
require "fileutils"
require "pathname"
require "rexml/document"
require "rexml/formatters/default"

APP = Pathname.new(__dir__).parent
CHECK = ARGV.include?("--check")
ARGV.delete("--check")
PLATFORM = ARGV.fetch(0) { abort "Usage: ruby configure.rb android|ios [--check]" }
def read(path) = File.read(path.to_s)
def write(path, value) = File.write(path.to_s, value)
def copy(source, destination)
  FileUtils.mkdir_p(File.dirname(destination.to_s))
  FileUtils.cp(source.to_s, destination.to_s)
end

def check_file(errors, label, path, expected)
  unless File.exist?(path.to_s)
    errors << "#{label} is missing: #{path}"
    return false
  end
  actual = File.read(path.to_s)
  unless actual == expected
    errors << "#{label} has drifted from its source template: #{path}"
    return false
  end
  true
end

def check_android(errors, android)
  manifest = android / "src/main/AndroidManifest.xml"
  if File.exist?(manifest.to_s)
    xml = File.read(manifest.to_s)
    required = %w[CAMERA RECORD_AUDIO FOREGROUND_SERVICE FOREGROUND_SERVICE_DATA_SYNC
      FOREGROUND_SERVICE_MEDIA_PROCESSING WAKE_LOCK POST_NOTIFICATIONS].map { |p| "android.permission.#{p}" }
    required.each { |p| errors << "AndroidManifest.xml is missing permission #{p}" unless xml.include?(p) }
    %w[android.hardware.camera android.hardware.camera.autofocus android.hardware.microphone].each do |f|
      errors << "AndroidManifest.xml is missing feature #{f}" unless xml.include?(f)
    end
    errors << "AndroidManifest.xml is missing RenderForegroundService" unless xml.include?('android:name=".RenderForegroundService"')
    if ENV["HDRER_ANDROID_RELEASE"] == "1" && !xml.include?('android:label="HDRer"')
      errors << "AndroidManifest.xml is missing release label HDRer"
    end
  else
    errors << "AndroidManifest.xml is missing: #{manifest}"
  end
  activities = Dir.glob((android / "src/main/kotlin/**/MainActivity.kt").to_s)
  if activities.length != 1
    errors << "Expected exactly one generated MainActivity.kt, found #{activities.length}"
  else
    camera_source = read(APP / "platform/android/ProCamera.kt")
    check_file(errors, "MainActivity.kt", activities.first, camera_source)
    dir = Pathname.new(activities.first).parent
    check_file(errors, "RenderForegroundService.kt", dir / "RenderForegroundService.kt",
      read(APP / "platform/android/RenderForegroundService.kt"))
    check_file(errors, "ProVideo.kt", dir / "ProVideo.kt",
      read(APP / "platform/android/ProVideo.kt"))
  end
  notices = android / "src/main/assets/LibRaw"
  %w[COPYRIGHT LICENSE.CDDL LICENSE.LGPL].each do |name|
    check_file(errors, "LibRaw notice #{name}", notices / name,
      read(APP.parent / "mobile/vendor/libraw-src" / name))
  end
  gradle = android / "build.gradle.kts"
  if File.exist?(gradle.to_s)
    s = File.read(gradle.to_s)
    ["// HDRer native integration", "src/main/cpp/CMakeLists.txt",
     "-DOpenCV_DIR=", "minSdk = 26"].each do |marker|
      errors << "build.gradle.kts is missing #{marker.inspect}" unless s.include?(marker)
    end
    if ENV["HDRER_ANDROID_RELEASE"] == "1" && !s.include?('applicationId = "com.hdrer.hdrer_studio.release"')
      errors << "build.gradle.kts is missing release applicationId configuration"
    end
  else
    errors << "Android Gradle file is missing: #{gradle}"
  end
  cpp = android / "src/main/cpp/CMakeLists.txt"
  expected_cpp = read(APP / "platform/android/CMakeLists.txt").gsub("../../../../../core", "../../../../../../core")
  check_file(errors, "Android native CMakeLists.txt", cpp, expected_cpp)
end

def check_ios(errors)
  runner = APP / "ios"
  unless Dir.exist?((runner / "Runner").to_s)
    puts "iOS Runner project not present; generated-file drift check skipped."
    return false
  end
  info = runner / "Runner/Info.plist"
  if File.exist?(info.to_s)
    document = REXML::Document.new(File.read(info.to_s))
    dict = document.elements["plist/dict"]
    if dict.nil?
      errors << "Invalid iOS Info.plist"
    else
      { "NSCameraUsageDescription" => "Capture photos, exposure brackets and local videos.",
        "NSMicrophoneUsageDescription" => "Record microphone audio in videos when you enable audio." }.each do |key, value|
        key_node = dict.elements.to_a.find { |node| node.name == "key" && node.text == key }
        value_node = key_node&.next_element
        unless key_node && value_node && value_node.text == value
          errors << "Info.plist #{key} is missing or differs from configure.rb"
        end
      end
    end
  else
    errors << "Info.plist is missing: #{info}"
  end
  delegate = runner / "Runner/AppDelegate.swift"
  if File.exist?(delegate.to_s)
    source = File.read(delegate.to_s)
    camera = File.read((APP / "platform/ios/ProCamera.swift").to_s)
    video = File.read((APP / "platform/ios/ProVideo.swift").to_s)
    errors << "AppDelegate.swift is missing ProCameraFactory registration" unless source.include?("ProCameraFactory.install(")
    errors << "AppDelegate.swift does not contain the current ProCamera.swift" unless source.include?(camera)
    errors << "AppDelegate.swift does not contain the current ProVideo.swift" unless source.include?(video)
  else
    errors << "AppDelegate.swift is missing: #{delegate}"
  end
  podfile = runner / "Podfile"
  if File.exist?(podfile.to_s)
    s = File.read(podfile.to_s)
    errors << "Podfile is missing HDRerCore local pod" unless s.include?("pod 'HDRerCore', :path => '../..'")
    errors << "Podfile is missing iOS 16 deployment target" unless s.include?("platform :ios, '16.0'")
  else
    errors << "Podfile is missing: #{podfile}"
  end
  xcconfigs = Dir.glob((runner / "Flutter/*.xcconfig").to_s).reject { |p| File.basename(p) == "Generated.xcconfig" }
  errors << "No Flutter xcconfig files found for FFI export flags" if xcconfigs.empty?
  xcconfigs.each do |path|
    s = File.read(path)
    unless s.include?("// HDRer FFI exports") && s.include?("hdrer_core_abi_version")
      errors << "#{path} is missing HDRer FFI export flags"
    end
  end
  true
end

case PLATFORM
when "android"
  android = APP / "android/app"
  if CHECK
    errors = []
    check_android(errors, android)
    abort errors.join("\n") unless errors.empty?
    puts "Android generated files are in sync."
    exit 0
  end
  manifest = android / "src/main/AndroidManifest.xml"
  xml = read(manifest)
  if !xml.include?("android.permission.CAMERA")
    raise "Expected generated Android application manifest" unless xml.include?("<application")
    xml.sub!("<application", %q{<uses-permission android:name="android.permission.CAMERA" />
    <uses-feature android:name="android.hardware.camera" android:required="false" />
    <uses-feature android:name="android.hardware.camera.autofocus" android:required="false" />
    <application})
  end
  if !xml.include?("android.permission.RECORD_AUDIO")
    xml.sub!("<application", %Q{<uses-permission android:name="android.permission.RECORD_AUDIO" />
    <uses-feature android:name="android.hardware.microphone" android:required="false" />
    <application})
  end
  %w[FOREGROUND_SERVICE FOREGROUND_SERVICE_DATA_SYNC FOREGROUND_SERVICE_MEDIA_PROCESSING WAKE_LOCK POST_NOTIFICATIONS].each do |permission|
    unless xml.include?("android.permission.#{permission}")
      xml.sub!("<application", %Q{<uses-permission android:name="android.permission.#{permission}" />
    <application})
    end
  end
  unless xml.include?('android:name=".RenderForegroundService"')
    xml.sub!("</application>", %q{    <service android:name=".RenderForegroundService"
            android:exported="false" android:stopWithTask="false"
            android:foregroundServiceType="dataSync|mediaProcessing" />
    </application>})
  end
  if ENV["HDRER_ANDROID_RELEASE"] == "1"
    xml.gsub!('android:label="hdrer_studio"', 'android:label="HDRer"')
  end
  write(manifest, xml)

  activities = Dir.glob((android / "src/main/kotlin/**/MainActivity.kt").to_s)
  raise "Expected exactly one generated MainActivity.kt" unless activities.length == 1
  activity = Pathname.new(activities.first)
  camera = APP / "platform/android/ProCamera.kt"
  source = read(activity)
  camera_source = read(camera)
  unless source.include?("private const val CAMERA")
    expected = /class MainActivity\s*:\s*FlutterActivity\(\)\s*(?:\{\s*\})?\s*$/
    raise "Unexpected generated Flutter activity" unless expected.match?(source)
    raise "Generated activity package differs from camera template" unless source.lines.first.strip == camera_source.lines.first.strip
    write(activity, camera_source)
  end
  source = read(activity)
  raise "MainActivity is missing the background-render bridge" if source.include?("private const val CAMERA") && !source.include?("RenderBackground.attach")
  raise "Android camera sources differ; sync MainActivity.kt with ProCamera.kt" unless source == camera_source
  copy(APP / "platform/android/RenderForegroundService.kt", activity.parent / "RenderForegroundService.kt")
  copy(APP / "platform/android/ProVideo.kt", activity.parent / "ProVideo.kt")
  notices = android / "src/main/assets/LibRaw"
  FileUtils.mkdir_p(notices)
  %w[COPYRIGHT LICENSE.CDDL LICENSE.LGPL].each do |name|
    copy(APP.parent / "mobile/vendor/libraw-src" / name, notices / name)
  end

  gradle = android / "build.gradle.kts"
  s = read(gradle)
  marker = "// HDRer native integration"
  unless s.include?(marker)
    raise "Unexpected generated Android Gradle file" unless s.include?("android {") && s.include?("defaultConfig {")
    s.sub!("android {", %q!android {
    // HDRer native integration
    externalNativeBuild {
        cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" }
    }!)
    s.sub!("defaultConfig {", %Q!defaultConfig {
        ndk { abiFilters += "arm64-v8a" }
        externalNativeBuild {
            cmake {
                arguments += listOf("-DOpenCV_DIR=${rootProject.projectDir.parentFile.parentFile}/mobile/vendor/android/OpenCV-android-sdk/sdk/native/jni", "-DANDROID_STL=c++_shared")
            }
        }!)
    s.sub!("minSdk = flutter.minSdkVersion", "minSdk = 26")
    s.sub!("ndkVersion = flutter.ndkVersion", 'ndkVersion = "27.2.12479018"')
  end
  if ENV["HDRER_ANDROID_RELEASE"] == "1"
    s.gsub!(/applicationId\s*=\s*"com\.hdrer\.hdrer_studio(?:\.release)?"/, 'applicationId = "com.hdrer.hdrer_studio.release"')
    raise "Release applicationId configuration failed" unless s.include?('applicationId = "com.hdrer.hdrer_studio.release"')
  end
  write(gradle, s)
  destination = android / "src/main/cpp"
  FileUtils.mkdir_p(destination)
  template = read(APP / "platform/android/CMakeLists.txt")
  write(destination / "CMakeLists.txt", template.gsub("../../../../../core", "../../../../../../core"))

when "ios"
  runner = APP / "ios"
  if CHECK
    errors = []
    checked = check_ios(errors)
    abort errors.join("\n") unless errors.empty?
    puts "iOS generated files are in sync." if checked
    exit 0
  end
  info = runner / "Runner/Info.plist"
  document = REXML::Document.new(read(info))
  dict = document.elements["plist/dict"] or raise "Invalid generated Info.plist"
  { "NSCameraUsageDescription" => "Capture photos, exposure brackets and local videos.",
    "NSMicrophoneUsageDescription" => "Record microphone audio in videos when you enable audio." }.each do |key, value|
    key_node = dict.elements.to_a.find { |node| node.name == "key" && node.text == key }
    if key_node
      value_node = key_node.next_element or raise "Missing plist value for #{key}"
      value_node.text = value
    else
      dict.add_element("key").text = key
      dict.add_element("string").text = value
    end
  end
  output = +"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
  REXML::Formatters::Default.new.write(document, output)
  write(info, output)

  delegate = runner / "Runner/AppDelegate.swift"
  source = read(delegate)
  unless source.include?("ProCameraFactory.install(")
    registration = /GeneratedPluginRegistrant\.register\(with:\s*([\w.]+)\)/
    match = registration.match(source) or raise "Missing Flutter plugin registry"
    registrar = match[1]
    source.sub!(match[0], match[0] + "\n    ProCameraFactory.install(#{registrar})")
    source += "\n" + read(APP / "platform/ios/ProCamera.swift") + "\n" + read(APP / "platform/ios/ProVideo.swift")
    write(delegate, source)
  end
  source = read(delegate)
  unless source.include?("final class ProVideoFactory")
    anchor = 'registrar.register(ProCameraFactory(registrar.messenger()), withId: proCameraID)'
    raise "Missing legacy camera factory" unless source.include?(anchor)
    source.sub!(anchor, anchor + "\n        registrar.register(ProVideoFactory(registrar.messenger()), withId: \"hdrer/pro-video\")\n        registrar.register(VideoReviewFactory(registrar.messenger()), withId: \"hdrer/video-review\")")
    source += "\n" + read(APP / "platform/ios/ProVideo.swift")
    write(delegate, source)
  end

  podfile = runner / "Podfile"
  s = read(podfile)
  unless s.include?("pod 'HDRerCore'")
    target = "target 'Runner' do"
    raise "Missing Runner Podfile target" unless s.include?(target)
    s.sub!(target, target + "\n  pod 'HDRerCore', :path => '../..'")
  end
  s.gsub!(/^#?\s*platform :ios,.*$/, "platform :ios, '16.0'")
  s = "platform :ios, '16.0'\n"  + s unless s.include?("platform :ios,")
  write(podfile, s)

  symbols = %w[
    hdrer_core_abi_version hdrer_project_create_error_v1 hdrer_project_create_grouped
    hdrer_project_create_rotational hdrer_project_create_calibrated hdrer_project_create_stack
    hdrer_project_create_shared_v1 hdrer_project_completed hdrer_project_run hdrer_project_reset
    hdrer_project_compact_v1 hdrer_storage_clone_v1 hdrer_storage_usage_v1 hdrer_analysis_error_v1
    hdrer_analyze_paths hdrer_raw_version_v1 hdrer_raw_preview_v1 hdrer_editor_v1
    hdrer_project_export_v1 hdrer_project_export_v2 hdrer_project_view_v1 hdrer_project_view_v2
    hdrer_project_view_v3 hdrer_project_gpu_proof_v1 hdrer_project_inspect_v1 hdrer_project_source_info_v1
    hdrer_project_run_v2 hdrer_cancel_token_create hdrer_cancel_token_cancel
    hdrer_cancel_token_cancelled hdrer_cancel_token_destroy
    hdrer_rgbe_writer_open_v2 hdrer_rgbe_reader_metadata
    hdrer_ultra_hdr_gainmap_v1 hdrer_ultra_hdr_xmp_v1 hdrer_ultra_hdr_xmp_v2 hdrer_ultra_hdr_assemble_v1 hdrer_semantic_proxy_v1
    hdrer_dng_write_wire hdrer_gyro_prior_v1 hdrer_register_pair_gyro_v1
  ]
  flags = symbols.map { |symbol| "-Wl,-u,_#{symbol} -Wl,-exported_symbol,_#{symbol}" }.join(" ")
  Dir.glob((runner / "Flutter/*.xcconfig").to_s).each do |path|
    next if File.basename(path) == "Generated.xcconfig"
    contents = read(path)
    unless contents.include?("// HDRer FFI exports")
      write(path, contents + "\n// HDRer FFI exports\nOTHER_LDFLAGS = $(inherited) #{flags}\n")
    end
  end
else
  abort "Usage: ruby configure.rb android|ios [--check]"
end
