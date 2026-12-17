#!/bin/bash
# Builds ANGLE (OpenGL ES on Metal) from the WebKit tree into gfx/angle.xcarchive.
set -e
G="$(cd "$(dirname "$0")" && pwd)"
cd "$G/src/WebKit/Source/ThirdParty/ANGLE"
exec nice -n 15 xcodebuild archive -archivePath "$G/angle" -scheme ANGLE -sdk macosx -arch arm64 \
  -configuration Release -derivedDataPath "$G/angle-dd" \
  WEBCORE_LIBRARY_DIR=/usr/local/lib NORMAL_UMBRELLA_FRAMEWORKS_DIR="" CODE_SIGNING_ALLOWED=NO \
  GCC_TREAT_WARNINGS_AS_ERRORS=NO MACOSX_DEPLOYMENT_TARGET=14.0 \
  WK_LIBCPP_ASSERTIONS_CFLAGS_MACOS_SINCE_1400=-D_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_FAST
