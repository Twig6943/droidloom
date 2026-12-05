#!/bin/sh

set -eu

# Always run from the directory next to this script
cd -- "$(dirname -- "$(realpath -- "$0")")"

# Packages needed on the build system:
# droidloom-runtime droidloom-image droidloom-base
# droidloom-gapps (optional; set DROIDLOOM_GAPPS=1 to bundle it)
# zenity-rs
# See docs/BUILDING.md or the ship.yml workflow

ARCH=$(uname -m)
VERSION=${VERSION:-$(pacman -Q droidloom-base | awk '{print $2; exit}')}
export ARCH VERSION

if [ "${DROIDLOOM_GAPPS:-0}" = "1" ]; then
    VARIANT="-GApps"
else
    VARIANT="-Vanilla"
fi

export OUTPATH=./dist
export OUTNAME="Droidloom${VARIANT}-${VERSION}-${ARCH}.AppImage"
export ADD_HOOKS="self-updater.hook"
export ICON=DUMMY
export DESKTOP=/usr/share/applications/droidloom-install-apk.desktop
export MAIN_BIN=/usr/bin/droidloomctl

SHARUN="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/useful-tools/quick-sharun.sh"
DL_LIB_LINK=/tmp/droidloom-appimage-lib

rm -rf ./AppDir ./dist

wget --retry-connrefused --tries=30 "$SHARUN" -O ./quick-sharun
chmod +x ./quick-sharun

# Deploy dependencies
./quick-sharun \
    /usr/bin/droidloomd \
    /usr/bin/droidloomctl \
    /usr/bin/droidloom-applications \
    /usr/bin/droidloom-audio \
    /usr/bin/droidloom-devices \
    /usr/bin/droidloom-doctor \
    /usr/bin/droidloom-gpu-server \
    /usr/bin/droidloom-supervisor \
    /usr/bin/droidloom-wayland \
    /usr/lib/droidloom \
    /usr/lib/droidloom/images/images/product.img \
    /usr/lib/droidloom/images/images/system.img \
    /usr/lib/droidloom/images/images/system_ext.img \
    /usr/lib/droidloom/images/images/vendor.raw.img \
    /usr/lib/droidloom/runtime \
    /usr/lib/systemd/system \
    /usr/lib/systemd/user \
    /usr/share/droidloom \
    /usr/share/polkit-1/actions \
    /usr/bin/zenity

# Deploy GApps (optional)
if [ "${DROIDLOOM_GAPPS:-0}" = "1" ]; then
    pacman -Q droidloom-gapps >/dev/null

    ./quick-sharun \
        /usr/lib/droidloom/addons/gapps \
        /usr/share/licenses/droidloom-gapps \
        /usr/share/doc/droidloom-gapps
fi

# Ship only Droidloom's units and policy out of the system directories
find ./AppDir/lib/systemd ./AppDir/share/polkit-1 \
    \! -name '*droidloom*' \( -type f -o -type l \) -delete
find ./AppDir/lib/systemd ./AppDir/share/polkit-1 -depth -type d -empty -delete

# Deploy hooks & the directory file for the start menu
cp -f ./hooks/*.hook ./AppDir/bin/
mkdir -p ./AppDir/share/desktop-directories
cp -f /usr/share/desktop-directories/droidloom.directory ./AppDir/share/desktop-directories

# Fix Droidloom paths
sed -i "s|/usr/lib/droidloom|$DL_LIB_LINK/droidloom|g" \
    ./AppDir/share/droidloom/cell-template.json

# Link Droidloom binaries
for bin in droidloomctl droidloomd droidloom-supervisor \
           droidloom-package-helper droidloom-wayland \
           droidloom-applications droidloom-audio \
           droidloom-devices droidloom-gpu-server; do
    ln -sfn "../../bin/$bin" "./AppDir/lib/droidloom/$bin"
done

# Replace Sharun wrappers with original binaries
find ./AppDir/lib/droidloom -type f -samefile ./AppDir/sharun |
while IFS= read -r wrapper; do
    name=${wrapper##*/}
    real="./AppDir/shared/bin/$name"

    [ -f "$real" ] || continue

    rm -f "$wrapper"
    cp -p "$real" "$wrapper"
done

# Pin the extraction directory so repeated launches reuse it instead of
# leaving a new ~3 GiB tree in /tmp every time.
BUILD_ID=$(
    {
        cat ./AppDir/share/droidloom/package.json
        find ./AppDir \
            \( -type f -printf 'f %P %s %T@\n' \) -o \
            \( -type l -printf 'l %P -> %l\n' \)
    } | LC_ALL=C sort | md5sum | cut -c1-12
)

# Turn AppDir into AppImage
# Disable FUSE since we run into limitations with actions that require elevated
# rights; appimagetool bakes ADD_PERMA_ENV_VARS into the runtime's env section
echo 'unset APPIMAGE_EXTRACT_AND_RUN' >> ./AppDir/.env
export ADD_PERMA_ENV_VARS="APPIMAGE_EXTRACT_AND_RUN=1
APPIMAGE_TARGET_DIR=/tmp/droidloom-appimage-$BUILD_ID"

./quick-sharun --make-appimage

# A full test needs a Wayland session and elevated rights, so smoke-test only
./quick-sharun --simple-test ./dist/*.AppImage
