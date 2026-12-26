#!/bin/sh
set -eu
cd "$(dirname "$0")"
./build.sh
xcrun swiftc Session.swift tests/HistoryTests.swift -o build/history-tests
build/history-tests
xcrun swiftc Session.swift TraceModel.swift tests/SessionTests.swift -o build/session-tests
build/session-tests
/usr/bin/python3 -I -u tests/test_driver.py -v
xcrun swiftc -parse-as-library main.swift Session.swift TraceModel.swift TraceView.swift \
    tests/AttachmentTests.swift -o build/attachment-tests
build/attachment-tests
