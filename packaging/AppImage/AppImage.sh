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

# Uncomment these if youre building on your host machine
# to not have to use the I_WANT_FAT_APPIMAGE env var
# For some reason droidloom-wayland requires I_WANT_FAT_APPIMAGE on non vps machine
# export STRACE_BINARY="droidloomd droidloomctl droidloom-applications droidloom-audio droidloom-devices droidloom-doctor droidloom-gpu-server droidloom-supervisor"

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
    /usr/lib/droidloom/droidloom-package-helper \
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

# Until a less hacky way is found this is the way:
# quick-sharun rewrites the hardcoded /usr/lib and /usr/share paths in the
# binaries it deploys to random /tmp names, and generates a hook that links
# those names back into the AppDir. Everything we run outside of AppRun
# (pkexec, systemd) must use the same names.
path_mapping_hook=./AppDir/bin/01-path-mapping-hardcoded.hook
tmp_lib=$(sed -n 's/^_tmp_lib=//p' "$path_mapping_hook")
tmp_share=$(sed -n 's/^_tmp_share=//p' "$path_mapping_hook")
if [ -z "$tmp_lib" ] || [ -z "$tmp_share" ]; then
    echo "ERROR: quick-sharun did not generate the hardcoded path mapping" >&2
    exit 1
fi

# The helper is started through pkexec and from systemd, where the sharun
# wrapper does not have the environment it needs. Keep a real, path-patched
# copy at the path droidloomctl resolves.
helper=./AppDir/shared/bin/droidloom-package-helper
if [ ! -f "$helper" ]; then
    echo "ERROR: the deployed droidloom-package-helper was not found" >&2
    exit 1
fi
# Keep every substitution the same length: sed on an ELF file shifts the
# offsets of everything after the match otherwise. /usr/bin paths are left
# alone; they are only used by package-manager removal.
sed -i \
    -e "s|/usr/lib/droidloom|/tmp/$tmp_lib/droidloom|g" \
    -e "s|/usr/share/droidloom|/tmp/$tmp_share/droidloom|g" \
    "$helper"
rm -f ./AppDir/lib/droidloom/droidloom-package-helper
cp -p "$helper" ./AppDir/lib/droidloom/droidloom-package-helper

# The cell template is read as root during setup and must point at the
# bundled runtime, not at the host's /usr/lib.
sed -i \
    -e "s|/usr/lib/droidloom|/tmp/$tmp_lib/droidloom|g" \
    -e "s|/usr/share/droidloom|/tmp/$tmp_share/droidloom|g" \
    ./AppDir/share/droidloom/cell-template.json

# pkexec matches its polkit action by the exact helper path.
sed -i \
    -e "s|/usr/lib/droidloom|/tmp/$tmp_lib/droidloom|g" \
    ./AppDir/share/polkit-1/actions/org.droidloom.setup.policy

# Expose the remaining binaries under the mapped lib path used by the
# systemd units.
for bin in droidloomctl droidloomd droidloom-supervisor droidloom-wayland \
           droidloom-applications droidloom-audio droidloom-devices \
           droidloom-gpu-server droidloom-doctor; do
    ln -sfn "../../bin/$bin" "./AppDir/lib/droidloom/$bin"
done

# quick-sharun wraps every ELF it deploys in a sharun launcher. The Android
# binaries under current/ and runtime/ run inside the cell with Android's own
# linker, where the host launcher cannot work, so put the real files back.
# The top level entries above are symlinks and the helper is already real.
find ./AppDir/lib/droidloom -type f -samefile ./AppDir/sharun |
while IFS= read -r wrapper; do
    name=${wrapper##*/}
    real=./AppDir/shared/bin/$name
    [ -f "$real" ] || continue
    rm -f "$wrapper"
    cp -p "$real" "$wrapper"
done

# Rewrite the bundled unit files to use the bundled binaries.
for unit in ./AppDir/lib/systemd/system/droidloom*.service \
            ./AppDir/lib/systemd/user/droidloom*.service \
            ./AppDir/lib/systemd/user/droidloom*.socket; do
    [ -f "$unit" ] || continue
    sed -i \
        -e "s|/usr/bin/droidloom|/tmp/$tmp_lib/droidloom/droidloom|g" \
        -e "s|/usr/lib/droidloom|/tmp/$tmp_lib/droidloom|g" \
        -e "s|/usr/share/droidloom|/tmp/$tmp_share/droidloom|g" \
        -e "s|/tmp/droidloom-appimage-lib|/tmp/$tmp_lib|g" \
        -e "s|/usr/lib/environment.d/60-droidloom.conf|/etc/droidloom/runtime.env|g" \
        "$unit"
done

# The daemon defaults to /usr/bin/droidloom-supervisor
# which only exists in a system package install.
system_unit=./AppDir/lib/systemd/system/droidloomd.service
if [ -f "$system_unit" ] && ! grep -q -- '--supervisor' "$system_unit"; then
    sed -i \
        "s|^ExecStart=/tmp/$tmp_lib/droidloom/droidloomd$|& --supervisor /tmp/$tmp_lib/droidloom/droidloom-supervisor|" \
        "$system_unit"
fi

# Turn AppDir into AppImage
echo 'unset APPIMAGE_EXTRACT_AND_RUN' >> ./AppDir/.env

# Do NOT set APPIMAGE_EXTRACT_AND_RUN=1 by default. It seems to unpack
# everything to /tmp and eventually causes crashes due to out of space
# this seemingly happens since android image is bundled in this unlike waydroid maybe?
# AppRun extracts the image into the user's own data folder instead, where that
# space exists and where root, which pkexec and systemd run as, can read it:
# a FUSE mount is readable by the mounting user alone. See
# hooks/00-extracted-appdir.hook.
./quick-sharun --make-appimage
