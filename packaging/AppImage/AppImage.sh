#!/bin/sh

set -eu

# Use the dir next to this script
CURRENTDIR="$(dirname -- "$(realpath -- "$0")")"
cd -- "$CURRENTDIR"

# Have these packages
# droidloom-runtime
# droidloom-image
# droidloom-base
# droidloom-gapps (optional) / Set DROIDLOOM_GAPPS=1 to bundle gapps to the AppImage
# zenity-rs
# Installed on the system you're going to build an AppImage on.
# See docs/BUILDING.md to see how those packages can be built, or run ship.yml workflow

ARCH=$(uname -m)
VERSION=$(pacman -Q droidloom-base | awk '{print $2; exit}')
export ARCH VERSION

if [ "${DROIDLOOM_GAPPS:-0}" = "1" ]; then
    VARIANT="-GApps"
else
    VARIANT="-Vanilla"
fi

export OUTPATH=./dist
export OUTNAME="Droidloom${VARIANT}-${VERSION}-${ARCH}.AppImage"

export ADD_HOOKS="self-updater.hook"

#export UPINFO="gh-releases-zsync|${GITHUB_REPOSITORY%/*}|${GITHUB_REPOSITORY#*/}|latest|*$ARCH.AppImage.zsync"
export ICON=DUMMY
export DESKTOP=/usr/share/applications/droidloom-install-apk.desktop
export MAIN_BIN=/usr/bin/droidloomctl

SHARUN="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/useful-tools/quick-sharun.sh"
DL_LIB_LINK=/tmp/droidloom-appimage-lib

rm -rf ./AppDir ./dist

# Download quick-sharun
#wget --retry-connrefused --tries=30 "$SHARUN" -O ./quick-sharun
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
    /usr/share/droidloom \
    /usr/share/desktop-directories/droidloom.directory \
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

mkdir -p \
    ./AppDir/bin \
    ./AppDir/share/droidloom/systemd/system \
    ./AppDir/share/droidloom/systemd/user \
    ./AppDir/share/desktop-directories \
    ./AppDir/lib/systemd/user \
    ./AppDir/share/applications

# Deploy hooks & the directory file for the start menu
cp -f ./hooks/*.hook ./AppDir/bin/
cp -f /usr/share/desktop-directories/droidloom.directory ./AppDir/share/desktop-directories

# Fix Droidloom paths
sed -i "s|/usr/lib/droidloom|$DL_LIB_LINK/droidloom|g" \
    ./AppDir/share/droidloom/cell-template.json

# Deploy systemd units
sed \
    -e "s|/usr/bin/droidloom|$DL_LIB_LINK/droidloom/droidloom|g" \
    -e "s|^ExecStart=$DL_LIB_LINK/droidloom/droidloomd$|ExecStart=$DL_LIB_LINK/droidloom/droidloomd --supervisor $DL_LIB_LINK/droidloom/droidloom-supervisor|" \
    /usr/lib/systemd/system/droidloomd.service \
    > ./AppDir/share/droidloom/systemd/system/droidloomd.service

for unit in /usr/lib/systemd/user/droidloom*.service \
            /usr/lib/systemd/user/droidloom*.socket; do
    [ -f "$unit" ] || continue

    sed "s|/usr/bin/droidloom|$DL_LIB_LINK/droidloom/droidloom|g" \
        "$unit" > "./AppDir/share/droidloom/systemd/user/${unit##*/}"
done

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
DL_TARGET=/tmp/droidloom-appimage-$BUILD_ID

# Turn AppDir into AppImage

echo 'unset APPIMAGE_EXTRACT_AND_RUN' >> ./AppDir/.env
ADD_PERMA_ENV_VARS="APPIMAGE_EXTRACT_AND_RUN=1
APPIMAGE_TARGET_DIR=$DL_TARGET
./quick-sharun --make-appimage
popd >/dev/null
