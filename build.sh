#!/bin/bash
# Unsigned IPA banata hai
set -e
brew install xcodegen
xcodegen generate
xcodebuild -project SmoothMKV.xcodeproj -scheme SmoothMKV -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
mkdir -p Payload
cp -R build/Build/Products/Release-iphoneos/SmoothMKV.app Payload/
zip -qry SmoothMKV.ipa Payload
