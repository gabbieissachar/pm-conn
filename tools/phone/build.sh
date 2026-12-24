#!/bin/bash
# Build the iPhone reader app for the iOS Simulator (decision NR4=b): the shared native reader (Sources/ConnReader), the dictation engine it
# speaks to (Sources/ConnDictation) and the app's own files (phone/ConnReaderPhone) compiled into one module with swiftc, no Xcode project, as Conn itself builds without one. For the processor of the Mac it runs on (a hosted CI Mac is often an Intel one). Signed ad
# hoc, which the simulator accepts; nothing here signs for a device. Writes build/phone/ConnReaderPhone.app.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
app="$repo/build/phone/ConnReaderPhone.app"
mkdir -p "$app"
sources=()
while IFS= read -r f; do sources+=("$f"); done < <(find "$repo/Sources/ConnReader" "$repo/Sources/ConnDictation" "$repo/phone/ConnReaderPhone" -name '*.swift' | sort)
xcrun swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" -O -parse-as-library -module-name ConnReaderPhone \
  "${sources[@]}" -o "$app/ConnReaderPhone"
cp "$repo/phone/ConnReaderPhone/Info.plist" "$app/Info.plist"
codesign --force --sign - "$app" >/dev/null
echo "built $app (${#sources[@]} files)"
