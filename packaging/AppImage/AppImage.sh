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
    VARIANT="GApps"
else
    VARIANT="Vanilla"
fi

export OUTPATH=./dist
export OUTNAME="Droidloom-${VARIANT}-${VERSION}-${ARCH}.AppImage"
export ADD_HOOKS="self-updater.hook"
export ICON=DUMMY
export DESKTOP=/usr/share/applications/droidloom-install-apk.desktop
export MAIN_BIN=/usr/bin/droidloomctl

SHARUN="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/useful-tools/quick-sharun.sh"

rm -rf ./AppDir ./dist

wget --retry-connrefused --tries=30 -4 "$SHARUN" -O ./quick-sharun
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

# delete everything not related to the app
find ./AppDir/share/polkit-1/actions ./AppDir/lib/systemd/system ./AppDir/lib/systemd/user \
  -type f \
  ! -name '*droidloom*' \
  -delete

# Deploy GApps (optional)
if [ "${DROIDLOOM_GAPPS:-0}" = "1" ]; then
    pacman -Q droidloom-gapps >/dev/null

    ./quick-sharun \
        /usr/lib/droidloom/addons/gapps \
        /usr/share/licenses/droidloom-gapps
        # /usr/share/doc/droidloom-gapps # This directory doesn't get created in github actions for some reason
fi

# Deploy hooks & the directory file for the start menu
cp -f ./hooks/*.hook ./AppDir/bin/
mkdir -p ./AppDir/share/desktop-directories
cp -f /usr/share/desktop-directories/droidloom.directory ./AppDir/share/desktop-directories

# Turn AppDir into AppImage
echo 'unset APPIMAGE_EXTRACT_AND_RUN' >> ./AppDir/.env

# Do NOT set APPIMAGE_EXTRACT_AND_RUN=1 by default. It seems to unpack
# everything to /tmp and eventually causes crashes due to out of space
# this seemingly happens since android image is bundled in this unlike waydroid maybe?
# ADD_PERMA_ENV_VARS='APPIMAGE_EXTRACT_AND_RUN=1' ./quick-sharun --make-appimage

./quick-sharun --make-appimage
