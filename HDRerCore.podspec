Pod::Spec.new do |s|
  s.name = 'HDRerCore'
  s.version = '0.1.0'
  s.summary = 'Offline HDRer imaging engine'
  s.homepage = 'https://github.com/davlug3/hdrer'
  s.license = { :type => 'Proprietary' }
  s.author = 'HDRer'
  s.source = { :git => 'https://github.com/davlug3/hdrer.git' }
  s.static_framework = true
  s.ios.deployment_target = '16.0'
  raw = 'mobile/vendor/libraw-src'
  sources = File.readlines(File.join(__dir__, raw, 'sources.txt'), chomp: true)
  s.preserve_paths = ["mobile/compute/rank.inc", "mobile/compute/dispatch.h", "core/src/*.inc", "#{raw}/**/*"]
  s.resources = ["#{raw}/COPYRIGHT", "#{raw}/LICENSE.CDDL", "#{raw}/LICENSE.LGPL"]
  s.source_files = sources.map { |f| "#{raw}/#{f}" } + [ 'mobile/compute/rank.mm', 'core/src/**/*.{cpp,h}', 'core/include/**/*.h']
  s.header_mappings_dir = 'core/include'
  s.vendored_frameworks = 'mobile/vendor/ios/opencv2.framework'
  s.frameworks = 'Accelerate', 'AVFoundation', 'CoreMedia', 'CoreMotion', 'CoreVideo', 'CoreGraphics', 'ImageIO', 'UIKit', 'CoreImage', 'QuartzCore', 'Metal'
  s.libraries = 'c++', 'z'
  s.pod_target_xcconfig = {
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++20',
    'HEADER_SEARCH_PATHS' => '$(inherited) "$(PODS_TARGET_SRCROOT)/core/include" "$(PODS_TARGET_SRCROOT)/mobile/vendor/libraw-src"',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'NO',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -fvisibility=default -DHDRER_STACK_COMPUTE -DHDRER_WITH_LIBRAW -DUSE_ZLIB -DLIBRAW_NODLL'
  }
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -Wl,-u,_hdrer_core_abi_version -Wl,-u,_hdrer_project_create_error_v1 -Wl,-u,_hdrer_project_create_grouped -Wl,-u,_hdrer_project_create_rotational -Wl,-u,_hdrer_project_create_calibrated -Wl,-u,_hdrer_project_create_stack -Wl,-u,_hdrer_project_create_shared_v1 -Wl,-u,_hdrer_project_completed -Wl,-u,_hdrer_project_run -Wl,-u,_hdrer_project_run_v2 -Wl,-u,_hdrer_cancel_token_create -Wl,-u,_hdrer_cancel_token_cancel -Wl,-u,_hdrer_cancel_token_cancelled -Wl,-u,_hdrer_cancel_token_destroy -Wl,-u,_hdrer_project_reset -Wl,-u,_hdrer_project_compact_v1 -Wl,-u,_hdrer_storage_clone_v1 -Wl,-u,_hdrer_storage_usage_v1 -Wl,-u,_hdrer_analysis_error_v1 -Wl,-u,_hdrer_analyze_paths -Wl,-u,_hdrer_raw_version_v1 -Wl,-u,_hdrer_raw_preview_v1 -Wl,-u,_hdrer_project_export_v1 -Wl,-u,_hdrer_project_export_v2 -Wl,-u,_hdrer_project_view_v1 -Wl,-u,_hdrer_project_view_v2 -Wl,-u,_hdrer_project_view_v3 -Wl,-u,_hdrer_project_gpu_proof_v1 -Wl,-u,_hdrer_project_inspect_v1 -Wl,-u,_hdrer_rgbe_writer_open_v2 -Wl,-u,_hdrer_rgbe_reader_metadata -Wl,-u,_hdrer_ultra_hdr_gainmap_v1 -Wl,-u,_hdrer_ultra_hdr_xmp_v1 -Wl,-u,_hdrer_ultra_hdr_xmp_v2 -Wl,-u,_hdrer_ultra_hdr_assemble_v1 -Wl,-u,_hdrer_semantic_proxy_v1 -Wl,-u,_hdrer_project_source_info_v1'
  }
end
