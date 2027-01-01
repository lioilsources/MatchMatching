Pod::Spec.new do |s|
  s.name             = 'match_matching_p2p'
  s.version          = '0.2.2'
  s.summary          = 'Multipeer Connectivity pipe for match_matching_lobby.'
  s.description      = 'Nearby discovery and a reliable message channel over peer-to-peer Wi-Fi and Bluetooth, with no shared network.'
  s.homepage         = 'https://github.com/lioilsources/MatchMatching'
  s.license          = { :type => 'Proprietary', :text => 'Ol1n' }
  s.author           = { 'Ol1n' => 'business@olin.now' }
  s.source           = { :path => '.' }
  s.source_files     = 'match_matching_p2p/Sources/match_matching_p2p/**/*'
  s.frameworks       = 'MultipeerConnectivity'
  s.swift_version    = '5.0'

  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '11.0'

  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
