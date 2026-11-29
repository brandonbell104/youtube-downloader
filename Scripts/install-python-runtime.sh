#!/usr/bin/env bash
#
# Installs the embedded Python runtime into the app bundle at build time.
#
# Two things have to happen here rather than in a Copy Files phase:
#
#   1. The standard library ships once per xcframework slice, and lib-dynload's
#      ~70 binary extension modules are built per architecture. The slice that
#      matches PLATFORM_NAME is the one that gets installed.
#
#   2. App Store validation rejects loose Mach-O files anywhere in a bundle:
#
#        Invalid bundle structure. The "…/lib-dynload/_asyncio…so" binary file
#        is not permitted. Your app cannot contain standalone executables or
#        libraries, other than a valid CFBundleExecutable of supported bundles.
#
#      So each .so is repackaged as Frameworks/<module>.framework, whose
#      CFBundleExecutable is the module binary. Python finds them again through
#      the import hook in ytdlphub_bootstrap.py. This is the same shape
#      BeeWare's Briefcase produces for iOS.
#
# Run by the "Install the Python runtime" build phase. Every input can be
# overridden by environment variable so the packaging can be exercised off a
# Mac; set SKIP_CODESIGN=1 to skip signing.

set -euo pipefail

PLATFORM_NAME="${PLATFORM_NAME:-iphoneos}"
PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"
BUNDLE_ROOT="${CODESIGNING_FOLDER_PATH:-}"
VENDOR_DIR="${VENDOR_DIR:-${PROJECT_DIR}/Vendor}"

if [ -z "${BUNDLE_ROOT}" ]; then
    echo "error: CODESIGNING_FOLDER_PATH is not set and no bundle root was given."
    exit 1
fi

case "${PLATFORM_NAME}" in
    iphoneos)        SLICE="ios-arm64";                     PLATFORMS="iPhoneOS" ;;
    iphonesimulator) SLICE="ios-arm64_x86_64-simulator";    PLATFORMS="iPhoneSimulator" ;;
    *) echo "error: unsupported platform ${PLATFORM_NAME}"; exit 1 ;;
esac

STDLIB_SRC="$(find "${VENDOR_DIR}/Python.xcframework/${SLICE}/lib" -maxdepth 1 -type d -name 'python3.*' 2>/dev/null | head -1)"
if [ -z "${STDLIB_SRC}" ] || [ ! -f "${STDLIB_SRC}/encodings/__init__.py" ]; then
    echo "error: no Python standard library for ${SLICE}. Run Scripts/fetch-python.sh."
    exit 1
fi

STDLIB_DEST="${BUNDLE_ROOT}/python-stdlib"
FRAMEWORKS_DEST="${BUNDLE_ROOT}/Frameworks"

# ---------------------------------------------------------------- stdlib

echo "Installing the standard library from ${SLICE}"
# Replaced wholesale rather than synced: a stale copy from the other platform
# would carry the wrong architecture. cp rather than rsync so this runs the
# same way anywhere it is tested.
rm -rf "${STDLIB_DEST}"
mkdir -p "$(dirname "${STDLIB_DEST}")"
cp -R "${STDLIB_SRC}" "${STDLIB_DEST}"
# lib-dynload's contents become frameworks below; a copy left here would fail
# bundle validation.
rm -rf "${STDLIB_DEST}/lib-dynload"

# ---------------------------------------------------------------- modules

DYNLOAD_SRC="${STDLIB_SRC}/lib-dynload"
if [ ! -d "${DYNLOAD_SRC}" ]; then
    echo "error: ${DYNLOAD_SRC} is missing; the slice looks incomplete."
    exit 1
fi

mkdir -p "${FRAMEWORKS_DEST}"

# Frameworks from a previous build of the other platform would carry the wrong
# architecture, so clear the ones this script owns. Python.framework itself is
# installed by the Embed Frameworks phase and is left alone.
find "${FRAMEWORKS_DEST}" -maxdepth 1 -name '*.framework' -type d \
    ! -name 'Python.framework' -exec rm -rf {} + 2>/dev/null || true

count=0
for binary in "${DYNLOAD_SRC}"/*.so; do
    [ -e "${binary}" ] || continue
    base="$(basename "${binary}")"
    # _ssl.cpython-313-iphoneos.so -> _ssl
    module="${base%%.*}"

    framework="${FRAMEWORKS_DEST}/${module}.framework"
    mkdir -p "${framework}"
    cp "${binary}" "${framework}/${module}"

    # A bundle identifier may not contain underscores, and most of these module
    # names start with one. Mapping _ to - keeps them unique, since module
    # names never contain a hyphen.
    identifier="m$(printf '%s' "${module}" | tr '_' '-')"

    cat > "${framework}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>${module}</string>
	<key>CFBundleIdentifier</key>
	<string>org.python.stdlib.${identifier}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>${module}</string>
	<key>CFBundlePackageType</key>
	<string>FMWK</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>CFBundleSupportedPlatforms</key>
	<array>
		<string>${PLATFORMS}</string>
	</array>
	<key>MinimumOSVersion</key>
	<string>${DEPLOYMENT_TARGET}</string>
</dict>
</plist>
PLIST

    # The OpenSSL-backed modules ship an Apple privacy manifest. It describes
    # the bundle it sits in, so it belongs inside the framework under the name
    # Apple looks for.
    if [ -f "${DYNLOAD_SRC}/${module}.xcprivacy" ]; then
        cp "${DYNLOAD_SRC}/${module}.xcprivacy" "${framework}/PrivacyInfo.xcprivacy"
    fi

    count=$((count + 1))
done

available="$(find "${DYNLOAD_SRC}" -maxdepth 1 -name '*.so' | wc -l | tr -d ' ')"
echo "Packaged ${count} of ${available} binary modules as frameworks"
if [ "${count}" -eq 0 ]; then
    echo "error: no .so files found in ${DYNLOAD_SRC}"
    exit 1
fi
if [ "${count}" -ne "${available}" ]; then
    echo "error: ${available} modules were available but only ${count} were packaged."
    exit 1
fi

# ---------------------------------------------------------------- signing

if [ "${SKIP_CODESIGN:-0}" = "1" ]; then
    echo "Skipping code signing"
    exit 0
fi

if [ "${CODE_SIGNING_REQUIRED:-NO}" = "YES" ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    echo "Signing the module frameworks"
    find "${FRAMEWORKS_DEST}" -maxdepth 1 -name '*.framework' -type d \
        ! -name 'Python.framework' -print0 |
        while IFS= read -r -d '' framework; do
            codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY}" \
                --preserve-metadata=identifier,entitlements,flags \
                "${framework}" >/dev/null
        done
else
    echo "Code signing not required for this configuration"
fi
