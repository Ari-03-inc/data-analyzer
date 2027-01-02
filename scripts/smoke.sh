#!/usr/bin/env bash
# Opens a packaged app on a small CSV file and waits for its window, so a build
# that cannot start is never released.
#
#   scripts/smoke.sh dist/Data-Analyzer-0.3.0.dmg
#   xvfb-run -a scripts/smoke.sh dist/Data-Analyzer-x86_64.AppImage
#
# Linux needs an X display, a Vulkan driver (mesa-vulkan-drivers renders in
# software) and xdotool.
set -euo pipefail

package=${1:?usage: scripts/smoke.sh <dmg | AppImage>}
work=$(mktemp -d)
pid=
# shellcheck disable=SC2329 # The EXIT trap calls it.
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  if [[ -d "$work/dmg" ]]; then hdiutil detach -quiet -force "$work/dmg" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
printf 'name,value\na,1\nb,2\n' >"$work/smoke.csv"

case $package in
  *.dmg)
    mkdir "$work/dmg"
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/dmg" "$package"
    program="$work/dmg/Data Analyzer.app/Contents/MacOS/data-analyzer"
    # Prints the process that owns each normal window on screen, one per line.
    cat >"$work/windows.swift" <<'SWIFT'
import CoreGraphics
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
for window in windows as? [[String: Any]] ?? [] where window[kCGWindowLayer as String] as? Int == 0 {
    if let pid = window[kCGWindowOwnerPID as String] as? Int { print(pid) }
}
SWIFT
    swiftc -o "$work/windows" "$work/windows.swift"
    # Not `grep -q`: it stops at the first match, which can fail the command feeding it and,
    # with pipefail, hide the window it found.
    has_window() { "$work/windows" | grep -x "$pid" >/dev/null; }
    ;;
  *.AppImage)
    program=$(realpath "$package")
    # Runs without FUSE, which CI machines may not have.
    export APPIMAGE_EXTRACT_AND_RUN=1
    has_window() { xdotool search --onlyvisible --class '^dev\.ari3\.DataAnalyzer$' >/dev/null 2>&1; }
    ;;
  *) echo "Not a DMG or an AppImage: $package" >&2; exit 1 ;;
esac

"$program" "$work/smoke.csv" >"$work/log" 2>&1 &
pid=$!
for ((second = 0; second < 30; second++)); do
  sleep 1
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "$package quit instead of staying open:" >&2
    cat "$work/log" >&2
    exit 1
  fi
  if has_window; then
    # Still there a moment later, so drawing the first frames didn't crash it.
    sleep 3
    if kill -0 "$pid" 2>/dev/null && has_window; then
      echo "==> $package opened its window"
      exit 0
    fi
  fi
done
echo "$package opened no window in 30 seconds:" >&2
cat "$work/log" >&2
exit 1
