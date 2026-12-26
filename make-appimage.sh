#!/bin/sh

set -eu

ARCH=$(uname -m)
export ARCH
export OUTPATH=./dist
export ADD_HOOKS="self-updater.hook"
export UPINFO="gh-releases-zsync|${GITHUB_REPOSITORY%/*}|${GITHUB_REPOSITORY#*/}|latest|*$ARCH.AppImage.zsync"
export ICON=/usr/share/pixmaps/tacklecast.png
export DESKTOP=/usr/share/applications/tacklecast.desktop
export STARTUPWMCLASS=tacklecast

# Vulkan is mandatory: patch 0003 asks wgpu for Backends::VULKAN only, with
# no OpenGL fallback (the app's renderer targets Vulkan).
#
# DEPLOY_VULKAN_ALL=1 brings lavapipe (software Vulkan, from vulkan-swrast):
# quick-sharun skips it by default ("libvulkan_lvp.so pulls in LLVM",
# quick-sharun.sh:1334), but libLLVM is already bundled through libgallium, so
# the extra cost is ~2 MiB.
#
# OpenGL ends up deployed anyway: quick-sharun's dlopen scan sees the
# libEGL/libGL names in the binary and enables DEPLOY_OPENGL on its own.
# Harmless here because patch 0003 forces Vulkan, so wgpu never picks GL.
#
# Status: validated on v3.0.0. In the CI container (Arch, no host Vulkan ICD)
# the AppImage renders lavapipe at 144.1 rendered fps / 48.8 uploaded fps
# (log: "render summary", ./AppImage --test-nv12). Logs and settings are
# written under XDG dirs thanks to patch 0001.
export DEPLOY_VULKAN=1
export DEPLOY_VULKAN_ALL=1

# Deploy dependencies
quick-sharun /usr/bin/tacklecast

# Turn AppDir into AppImage
quick-sharun --make-appimage

# Test the app for 12 seconds. --test-nv12 makes it render a synthetic pattern,
# so a broken render path fails here instead of silently shipping.
quick-sharun --test ./dist/*.AppImage --test-nv12
