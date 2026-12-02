#!/bin/sh

set -eu

ARCH=$(uname -m)
VERSION=$(pacman -Q droidloom-base | awk '{print $2; exit}') # example command to get version of application here
export ARCH VERSION

SHARUN="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/useful-tools/quick-sharun.sh"
DEBLOATED_PKGS="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/useful-tools/get-debloated-pkgs.sh"

export OUTPATH=./dist
export ADD_HOOKS="self-updater.bg.hook"
#export UPINFO="gh-releases-zsync|${GITHUB_REPOSITORY%/*}|${GITHUB_REPOSITORY#*/}|latest|*$ARCH.AppImage.zsync"

export ICON=https://upload.wikimedia.org/wikipedia/commons/d/d7/Android_robot.svg
export DESKTOP=DUMMY
export MAIN_BIN=/usr/bin/droidloomctl

#export DEPLOY_PYTHON=1

#Remove leftovers
rm -rf AppDir dist

# ADD LIBRARIES
wget --retry-connrefused --tries=30 "$SHARUN" -O ./quick-sharun
chmod +x ./quick-sharun

# Deploy dependencies
./quick-sharun \
    /usr/lib/droidloom \
    /usr/share/droidloom \
    /usr/lib/droidloom/images \
    /usr/lib/droidloom/images/images \
    /usr/lib/droidloom/images/images/product.img \
    /usr/lib/droidloom/images/images/system.img \
    /usr/lib/droidloom/images/images/system_ext.img \
    /usr/bin/droidloom-applications \
    /usr/bin/droidloom-audio \
    /usr/bin/droidloom-devices \
    /usr/bin/droidloom-doctor \
    /usr/bin/droidloom-gpu-server \
    /usr/bin/droidloom-supervisor \
    /usr/bin/droidloom-wayland \
    /usr/bin/droidloomctl \
    /usr/bin/droidloomd \
    /usr/lib/droidloom \
    /usr/lib/droidloom/images/images \
    /usr/lib/droidloom/images/images/vendor.raw.img \
    /usr/lib/droidloom/runtime/* \
    /usr/lib/droidloom/runtime/bin* \

# quick-sharun gives the hardcoded-path mappings random names on every build,
# so the shipped configuration must not depend on them. The bootstrap hook
# creates this stable symlink from $APPDIR on every launch instead.
DL_LIB_LINK=/tmp/droidloom-appimage-lib

# Ship the AppImage bootstrap hook. Hooks placed directly in AppDir/bin are
# sourced by AppRun after quick-sharun's own path-mapping hook.
mkdir -p ./AppDir/bin
cp -f ./hooks/*.hook ./AppDir/bin/

# The package helper and droidloomctl read the cell template from quick-sharun's
# mapping for AppDir/share. Rewrite the template's absolute paths so the
# generated /etc/droidloom/cell.json points into the AppImage instead of the
# (absent) /usr/lib/droidloom.
sed -i "s|/usr/lib/droidloom|$DL_LIB_LINK/droidloom|g" \
    ./AppDir/share/droidloom/cell-template.json

# Systemd units are written with stable AppImage paths and are installed into
# the live system by hooks/20-droidloom-bootstrap.hook. /usr/bin/systemctl is
# left untouched on purpose: only droidloom* executables are redirected.
mkdir -p ./AppDir/share/droidloom/systemd/system \
         ./AppDir/share/droidloom/systemd/user

sed -e "s|/usr/bin/droidloom|$DL_LIB_LINK/droidloom/droidloom|g" \
    -e "s|^ExecStart=$DL_LIB_LINK/droidloom/droidloomd$|ExecStart=$DL_LIB_LINK/droidloom/droidloomd --supervisor $DL_LIB_LINK/droidloom/droidloom-supervisor|" \
    /usr/lib/systemd/system/droidloomd.service \
    > ./AppDir/share/droidloom/systemd/system/droidloomd.service

for unit in /usr/lib/systemd/user/droidloom*.service \
            /usr/lib/systemd/user/droidloom*.socket; do
    [ -f "$unit" ] || continue
    sed "s|/usr/bin/droidloom|$DL_LIB_LINK/droidloom/droidloom|g" "$unit" \
        > ./AppDir/share/droidloom/systemd/user/"${unit##*/}"
done

# Executables referenced by the shipped units are reached through the stable
# symlink the hook creates, so expose the sharun wrappers there.
# droidloom-package-helper must be redirected too: quick-sharun leaves it as a
# hardlink to sharun in lib/droidloom, and a sharun hardlink there cannot
# locate the real helper in shared/bin.
for bin in droidloomctl droidloomd droidloom-supervisor \
           droidloom-package-helper droidloom-wayland droidloom-applications \
           droidloom-audio droidloom-devices droidloom-gpu-server; do
    ln -sfn ../../bin/"$bin" ./AppDir/lib/droidloom/"$bin"
done

# quick-sharun also replaces the Android runtime executables with hardlinks to
# sharun. Those wrappers look for shared/bin next to themselves, but Android's
# linker executes the files inside the cell where only the runtime tree is
# mounted. Restore the real binaries so /system/bin/init and friends work.
find ./AppDir/lib/droidloom -type f -samefile ./AppDir/sharun |
while IFS= read -r wrapper; do
    name=${wrapper##*/}
    real=./AppDir/shared/bin/"$name"
    [ -f "$real" ] || continue
    rm -f "$wrapper"
    cp -p "$real" "$wrapper"
done

# Pin the extraction directory so repeated launches reuse it instead of
# leaving a new ~3 GiB tree in /tmp every time. uruntime refuses to reuse a
# directory made by a different AppImage, so the build id must change whenever
# AppDir changes. Hashing every file would read the 1+ GiB images; names,
# sizes and mtimes identify a build just as well, and every build refreshes
# the hook mtimes anyway.
BUILD_ID=$(
    {
        cat ./AppDir/share/droidloom/package.json
        find ./AppDir \
            \( -type f -printf 'f %P %s %T@\n' \) -o \
            \( -type l -printf 'l %P -> %l\n' \)
    } | LC_ALL=C sort | md5sum | cut -c1-12
)
DL_TARGET=/tmp/droidloom-appimage-$BUILD_ID

# Turn AppDir into AppImage.
# APPIMAGE_EXTRACT_AND_RUN: a root daemon cannot read a FUSE mount made by the
#   desktop user, so extract to plain files instead.
# APPIMAGE_TARGET_DIR: extract into one reusable, build-specific directory.
# NO_CLEANUP: keep those files after AppRun exits; the daemon keeps using them.
# DISABLE_AUTO_UPDATES: this AppImage carries no update information, so the
#   self-updater can only print "Invalid update information" noise.
ADD_PERMA_ENV_VARS="APPIMAGE_EXTRACT_AND_RUN=1
APPIMAGE_TARGET_DIR=$DL_TARGET
NO_CLEANUP=1
DISABLE_AUTO_UPDATES=1" ./quick-sharun --make-appimage
