#!/usr/bin/env bash
# Runs the NowfrogCore tests on Windows (MSVC env) or macOS/Linux. Extra args go to `swift test`.
cd "$(dirname "$0")/../Packages/NowfrogCore"
if command -v cmd >/dev/null 2>&1 && [ -n "${WINDIR:-}" ]; then
  cmd //c "..\..\scripts\swift-win.cmd test $*" 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g' | grep -vE "^\s*\|.*note:|modularization|_Builtin_stddef|SwiftShims|WinSDK' was built" 
else
  swift test "$@"
fi
