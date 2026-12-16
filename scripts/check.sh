#!/bin/bash
# Build and test. Prints one pass/fail line, the failure count and failing test names.
# Full logs: .build/check-build.log, .build/check-test.log
set -u
cd "$(dirname "$0")/.."
mkdir -p .build

if ! swift build >.build/check-build.log 2>&1; then
    errors=$(grep -c "error:" .build/check-build.log)
    echo "FAIL build: $errors errors"
    grep "error:" .build/check-build.log | sort -u | head -20
    exit 1
fi

# Command Line Tools ship swift-testing but SwiftPM does not find its macro plugin without Xcode.
CLT=$(xcode-select -p)
TESTING_FLAGS=()
if [ -d "$CLT/usr/lib/swift/host/plugins/testing" ]; then
    TESTING_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$CLT/usr/lib/swift/host/plugins/testing")
fi
swift test "${TESTING_FLAGS[@]}" >.build/check-test.log 2>&1
status=$?
# swift-testing: '✘ Test name() recorded an issue' / 'failed after'; XCTest: "Test Case '...' failed".
failing=$(grep -E "✘ Test .*(failed|recorded an issue)|Test Case '.*' failed" .build/check-test.log | grep -v "✘ Test run with" \
    | sed -E "s/.*✘ Test ([^ ]+(\([^)]*\))?).*/\1/; s/.*Test Case '-?\[?([^]']+)\]?' failed.*/\1/" | sort -u)
count=$(printf "%s" "$failing" | grep -c . || true)
summary=$(grep -E "✔ Test run with|✘ Test run with" .build/check-test.log | tail -1 | sed -E 's/^[^A-Za-z]*//')

if [ $status -eq 0 ] && [ "$count" -eq 0 ]; then
    echo "PASS ${summary:-swift test}"
    exit 0
fi
if [ "$count" -eq 0 ]; then
    echo "FAIL tests (exit $status): ${summary:-see .build/check-test.log}"
    grep -E "error:|fatal" .build/check-test.log | sort -u | head -20
    exit 1
fi
echo "FAIL $count failing: ${summary}"
echo "$failing"
exit 1
