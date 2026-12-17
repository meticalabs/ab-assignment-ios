Pod::Spec.new do |s|
  s.name         = "ABAssignmentKit"
  s.version      = "1.0.1"
  s.summary      = "Metica AB Assignment: decides on the device whether it is in the Metica or the Baseline group."
  s.homepage     = "https://github.com/meticalabs/ab-assignment-ios"
  s.license      = { :type => "Proprietary", :file => "LICENSE.md" }
  s.authors      = "Metica"
  s.source       = { :git => "https://github.com/meticalabs/ab-assignment-ios.git", :tag => s.version.to_s }

  s.platforms    = { :ios => "15.0" }
  s.swift_versions = ["6.0"]

  s.source_files = "Sources/ABAssignmentKit/**/*.swift"
  # The bundle name Swift Package Manager gives the target's resources, so the app ships the same layout either way.
  s.resource_bundles = { "ab-assignment-ios_ABAssignmentKit" => ["Sources/ABAssignmentKit/PrivacyInfo.xcprivacy"] }
end
