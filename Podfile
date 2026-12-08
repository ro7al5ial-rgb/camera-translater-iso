platform :ios, '16.0'

target 'ARTranslator' do
  # On-device translation (same Google models as the Android app: EN/AR/UR/HI/BN)
  pod 'GoogleMLKit/Translate'
  # On-device Hindi (Devanagari) text recognition. English/Arabic/Urdu use Apple Vision.
  pod 'GoogleMLKit/TextRecognitionDevanagari'
end

post_install do |installer|
  installer.pods_project.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
      c.build_settings['EXCLUDED_ARCHS[sdk=iphonesimulator*]'] = 'arm64'
    end
  end
end
