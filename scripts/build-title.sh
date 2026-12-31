#!/bin/sh
# Builds the library that names events with Apple's model on this Mac, from native/title/, to $1. It needs the
# macOS 27 SDK, of Xcode 27 or its Command Line Tools. Without it Phos names events after place and date only.
set -eu
cd "$(dirname "$0")/.."
xcrun swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 -emit-library -module-name PhosTitle \
    -Xlinker -weak_framework -Xlinker FoundationModels -Xlinker -install_name -Xlinker @rpath/libPhosTitle.dylib \
    native/title/Title.swift -o "$1"
