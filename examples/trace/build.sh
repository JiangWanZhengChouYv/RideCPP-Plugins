#!/bin/sh
# All plugin assets travel together, including the matching LLDB worker.
set -eu
cd "$(dirname "$0")"
dest=build/com.ridecpp.trace
mkdir -p "$dest"
for arch in arm64 x86_64; do
    xcrun swiftc -swift-version 5 -target "$arch-apple-macosx14.0" -emit-library -O \
        -module-name RideTrace main.swift Session.swift TraceModel.swift TraceView.swift \
        -o "build/trace-$arch.dylib"
done
xcrun lipo -create build/trace-arm64.dylib build/trace-x86_64.dylib -output "$dest/trace.dylib"
cp plugin.json driver.py "$dest/"
codesign --force --sign - "$dest/trace.dylib"
codesign --verify --strict "$dest/trace.dylib"
(cd "$dest" && /usr/bin/zip -q -X ../trace.zip trace.dylib plugin.json driver.py)
