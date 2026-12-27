#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint flutter_qjs_next.podspec' to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'flutter_qjs_next'
  s.version          = '2.2.2'
  s.summary          = 'A quickjs engine for flutter.'
  s.description      = <<-DESC
This plugin is a simple js engine for flutter using the `quickjs` project. Plugin currently supports all the platforms except web!
                       DESC
  s.homepage         = 'https://github.com/NanCunChild/flutter_qjs_next'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'NanCunChild' => 'https://github.com/NanCunChild' }
  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*.{h,m}', 'cxx/**/*.{c,cpp,h}'
  s.public_header_files = 'Classes/**/*.h'
  s.private_header_files = 'cxx/**/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '12.0'
  s.libraries = 'c++'
  pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_SYMBOLS_PRIVATE_EXTERN' => 'YES',
    'HEADER_SEARCH_PATHS' => '"${PODS_TARGET_SRCROOT}/cxx"',
  }
  codec_header = ENV['FLUTTER_QJS_CUSTOM_CODEC_HEADER']
  if codec_header && !codec_header.empty?
    codec_header = File.expand_path(codec_header, __dir__)
    unless File.file?(codec_header)
      raise "FLUTTER_QJS_CUSTOM_CODEC_HEADER must name an existing file: #{codec_header}"
    end
    if codec_header.match?(/[";\r\n]/)
      raise 'FLUTTER_QJS_CUSTOM_CODEC_HEADER contains unsupported characters'
    end
    pod_target_xcconfig['GCC_PREPROCESSOR_DEFINITIONS'] =
      "$(inherited) QJS_CUSTOM_CODEC_HEADER=\\\"#{codec_header.gsub(' ', '\\ ')}\\\""
  end
  s.pod_target_xcconfig = pod_target_xcconfig
  s.user_target_xcconfig = {
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
  s.prepare_command = 'sh ../cxx/prebuild.sh'
end
