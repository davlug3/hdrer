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
  s.source_files = 'core/src/**/*.{cpp,h}', 'core/include/**/*.h'
  s.header_mappings_dir = 'core/include'
  s.vendored_frameworks = 'mobile/vendor/ios/opencv2.framework'
  s.frameworks = 'Accelerate', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'CoreGraphics', 'ImageIO', 'UIKit', 'CoreImage', 'QuartzCore', 'Metal'
  s.libraries = 'c++', 'z'
  s.pod_target_xcconfig = {
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'HEADER_SEARCH_PATHS' => '$(inherited) "$(PODS_TARGET_SRCROOT)/core/include"',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'NO',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -fvisibility=default'
  }
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -Wl,-u,_hdrer_project_create_grouped -Wl,-u,_hdrer_project_create_rotational -Wl,-u,_hdrer_project_create_calibrated -Wl,-u,_hdrer_project_create_stack -Wl,-u,_hdrer_project_completed -Wl,-u,_hdrer_project_run -Wl,-u,_hdrer_project_reset -Wl,-u,_hdrer_analyze_paths'
  }
end
