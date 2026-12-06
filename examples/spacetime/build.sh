#!/bin/sh
# Builds the plugin beside this script.
set -eu
cd "$(dirname "$0")"
xcrun swiftc -emit-library -module-name spacetime -O \
  main.swift AnalysisPanel.swift Analyzer.swift -o spacetime.dylib
echo "built $(pwd)/spacetime.dylib"
