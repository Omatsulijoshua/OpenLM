Pod::Spec.new do |s|
  s.name             = 'sd_flutter_android'
  s.version          = '0.0.1'
  s.summary          = 'Run Stable Diffusion models locally on iOS/Android'
  s.description      = 'A Flutter plugin to run Stable Diffusion models locally using stable-diffusion.cpp'
  s.homepage         = 'http://example.com'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Your Company' => 'email@example.com' }
  s.source           = { :path => '.' }
  s.ios.deployment_target = '14.0'
  s.swift_version    = '5.0'
  s.dependency 'Flutter'

  # stable-diffusion.cpp (CPU, Metal, ggml, thirdparty) prebuilt by
  # ../scripts/build_sd_ios.sh into ios/sd_ios/lib/libsd_ios.a. Device (arm64) only.
  s.source_files       = 'Classes/**/*.{swift,h,m,mm}'
  s.vendored_libraries = 'sd_ios/lib/libsd_ios.a'
  s.preserve_paths     = 'sd_ios/**/*'
  s.requires_arc       = ['Classes/**/*.{swift,m,mm,h}']

  s.frameworks = 'Metal', 'MetalKit', 'MetalPerformanceShaders', 'Accelerate', 'Foundation'
  s.libraries  = 'c++'

  s.pod_target_xcconfig = {
    'GCC_PREPROCESSOR_DEFINITIONS'       => '$(inherited) NDEBUG=1',
    'OTHER_CPLUSPLUSFLAGS'               => '$(inherited) -std=c++17 -O3 -DNDEBUG',
    'CLANG_CXX_LANGUAGE_STANDARD'        => 'c++17',
    'HEADER_SEARCH_PATHS'                => '"$(PODS_TARGET_SRCROOT)/sd_ios/include"',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'arm64 x86_64 i386',
  }
end
