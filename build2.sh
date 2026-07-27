#!/usr/bin/env bash

# Constants
WORKDIR="$(pwd)"
if [ "$KVER" == "6.6" ]; then
  RELEASE="v0.3"
elif [ "$KVER" == "5.10" ]; then
  RELEASE="v0.3"
elif [ "$KVER" == "6.1" ]; then
  RELEASE="v0.1"
fi

KERNEL_NAME="Aetherium3.6-Eclipse"
USER="kaminarich"
HOST="KamiSU"
TIMEZONE="Asia/Jakarta"
ANYKERNEL_REPO="https://github.com/kaminarich/AnyKernel3"

if [ "$KVER" == "5.10" ]; then
  KERNEL_DEFCONFIG="gki_defconfig"
elif [ "$KVER" == "6.1" ]; then
  KERNEL_DEFCONFIG="gki_defconfig"
else
  KERNEL_DEFCONFIG="gki_defconfig"
fi

if [ "$KVER" == "6.6" ]; then
  KERNEL_REPO="https://github.com/ramabondanp/android_kernel_common-6.6.git"
  ANYKERNEL_BRANCH="master"
  KERNEL_BRANCH="android15-6.6-staging"
elif [ "$KVER" == "6.1" ]; then
  KERNEL_REPO="https://github.com/ramabondanp/android_kernel_common-6.1.git"
  ANYKERNEL_BRANCH="master"
  KERNEL_BRANCH="android14-6.1"
elif [ "$KVER" == "5.10" ]; then
  KERNEL_REPO="https://github.com/ramabondanp/android_kernel_common-5.10.git"
  ANYKERNEL_BRANCH="master"
  KERNEL_BRANCH="android12-5.10-staging"
fi

DEFCONFIG_TO_MERGE=""
GKI_RELEASES_REPO="https://github.com/kaminarich/gki-builder"
CLANG_URL="https://github.com/greenforce-project/greenforce_clang/releases/download/20260210/gf-clang-23.0.0-20260210.tar.gz"
CLANG_BRANCH=""
AK3_ZIP_NAME="$KERNEL_NAME-REL-KVER-VARIANT-BUILD_DATE.zip"
OUTDIR="$WORKDIR/out"
KSRC="$WORKDIR/ksrc"
KERNEL_PATCHES="$WORKDIR/kernel-patches"

exec > >(tee "$WORKDIR/build.log") 2>&1
trap 'error "Failed at line $LINENO [$BASH_COMMAND]"' ERR

source "$WORKDIR/functions.sh"
source "$WORKDIR/patch-auto-fix.sh"

retry_cmd() {
  local tries="$1"
  shift
  local n=1
  until "$@"; do
    if [ "$n" -ge "$tries" ]; then
      return 1
    fi
    log "Command failed, retrying ($n/$tries): $*"
    sleep $((n * 3))
    n=$((n + 1))
  done
}

clone_susfs_repo() {
  local branch="$1"
  local dest="$2"
  local archive_url="https://gitlab.com/simonpunk/susfs4ksu/-/archive/${branch}/susfs4ksu-${branch}.tar.gz"
  local tmp_archive="$WORKDIR/susfs-${branch}.tar.gz"
  local tmp_dir="$WORKDIR/.susfs-extract-${branch}"

  rm -rf "$dest" "$tmp_dir"
  rm -f "$tmp_archive"

  log "Cloning susfs4ksu branch ${branch}..."
  if retry_cmd 3 git clone --depth=1 -q https://gitlab.com/simonpunk/susfs4ksu -b "$branch" "$dest"; then
    return 0
  fi

  log "git clone failed for susfs4ksu branch ${branch}; trying archive fallback..."
  if retry_cmd 3 curl -L --fail --retry 3 --retry-all-errors -o "$tmp_archive" "$archive_url"; then
    mkdir -p "$tmp_dir" "$dest"
    tar -xf "$tmp_archive" -C "$tmp_dir"
    local extracted
    extracted="$(find "$tmp_dir" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    if [ -z "$extracted" ]; then
      error "Failed to extract susfs archive for branch ${branch}"
      return 1
    fi
    cp -a "$extracted"/. "$dest"/
    rm -rf "$tmp_dir" "$tmp_archive"
    return 0
  fi

  error "Failed to download susfs4ksu branch ${branch} via git clone and archive fallback"
  return 1
}

sudo -n timedatectl set-timezone "$TIMEZONE" || export TZ="$TIMEZONE"

log "Cloning kernel source from $(simplify_gh_url "$KERNEL_REPO")"
git clone -q --depth=1 "$KERNEL_REPO" -b "$KERNEL_BRANCH" "$KSRC"

cd "$KSRC"
LINUX_VERSION=$(make kernelversion)
LINUX_VERSION_CODE=${LINUX_VERSION//./}
DEFCONFIG_FILE=$(find ./arch/arm64/configs -name "$KERNEL_DEFCONFIG")

if [ "$KVER" == "5.10" ]; then
  log "Applying Infinix GT 20 Pro Camera Fix..."
  curl -L "https://github.com/ramabondanp/android_kernel_common-5.10/commit/4fe04b60009e.patch" -o infinix_cam.patch
  apply_patch_checked "infinix_cam.patch" "infinix-camera-fix"
  rm -f infinix_cam.patch
fi

log "Applying inject.sh patch..."
wget -qO Inject_500hz.sh https://raw.githubusercontent.com/kaminarich/build-kamisu/refs/heads/6.x/inject_ksu/Inject_500hz.sh
bash Inject_500hz.sh
rm Inject_500hz.sh

if [ "$KVER" == "6.1" ]; then
  log "Applying WiFi SM8650 patch..."
  curl -LSs https://github.com/OnePlus-12-Development/android_kernel_qcom_sm8650/commit/3e0cb08.patch -o wifi_sm8650.patch
  apply_patch_checked "wifi_sm8650.patch" "wifi-sm8650-fix" || log "WiFi SM8650 patch skipped or already applied."
  rm -f wifi_sm8650.patch
fi

log "Injecting custom KSU & SuSFS configs from GitHub..."
export KSU
export KSU_SUSFS
wget -qO inject.sh https://raw.githubusercontent.com/kaminarich/build-kamisu/refs/heads/6.x/inject_ksu/gki_defconfig.sh
bash inject.sh
rm inject.sh
cd "$WORKDIR"

log "Setting Kernel variant..."
case "$KSU" in
  "yes") VARIANT="KSU" ;;
  "kamisu") VARIANT="KamiSU" ;;
  "no") VARIANT="VNL" ;;
esac
susfs_included && VARIANT+="+SuSFS"

AK3_ZIP_NAME=${AK3_ZIP_NAME//KVER/$LINUX_VERSION}
AK3_ZIP_NAME=${AK3_ZIP_NAME//VARIANT/$VARIANT}

CLANG_DIR="$WORKDIR/clang"
CLANG_BIN="${CLANG_DIR}/bin"
if [ -z "$CLANG_BRANCH" ]; then
  log "🔽 Downloading Clang..."
  wget -qO clang-archive "$CLANG_URL"
  mkdir -p "$CLANG_DIR"
  case "$(basename "$CLANG_URL")" in
    *.tar.* | *.tgz)
      tar -xf clang-archive -C "$CLANG_DIR"
      ;;
    *.7z)
      7z x clang-archive -o"${CLANG_DIR}/" -bd -y > /dev/null
      ;;
    *)
      error "Unsupported file format"
      ;;
  esac
  rm clang-archive

  if [ "$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq 1 ] \
    && [ "$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type f | wc -l)" -eq 0 ]; then
    SINGLE_DIR=$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type d)
    mv "$SINGLE_DIR"/* "$CLANG_DIR/"
    rm -rf "$SINGLE_DIR"
  fi
else
  log "🔽 Cloning Clang..."
  git clone --depth=1 -q "$CLANG_URL" -b "$CLANG_BRANCH" "$CLANG_DIR"
fi

log "Cloning GNU Assembler..."
GAS_DIR="$WORKDIR/gas"
git clone --depth=1 -q \
  https://android.googlesource.com/platform/prebuilts/gas/linux-x86 \
  -b main \
  "$GAS_DIR"

export PATH="${CLANG_BIN}:${GAS_DIR}:$PATH"

COMPILER_STRING=$(clang -v 2>&1 | head -n 1 | sed 's/(https..*//' | sed 's/ version//')

cd "$KSRC"

if ksu_included; then
  for KSU_PATH in drivers/staging/kernelsu drivers/kernelsu KernelSU KernelSU-Next; do
    if [ -d "$KSU_PATH" ]; then
      log "KernelSU driver found in $KSU_PATH, Removing..."
      KSU_DIR=$(dirname "$KSU_PATH")

      [ -f "$KSU_DIR/Kconfig" ] && sed -i '/kernelsu/d' "$KSU_DIR/Kconfig"
      [ -f "$KSU_DIR/Makefile" ] && sed -i '/kernelsu/d' "$KSU_DIR/Makefile"

      rm -rf "$KSU_PATH"
    fi
  done

  install_ksu 'pershoot/KernelSU-Next' 'dev-susfs'
  config --enable CONFIG_KSU

  cd KernelSU-Next
  patch -p1 < "$KERNEL_PATCHES/ksu/ksun-add-more-managers-support.patch"
  cd "$OLDPWD"

  log "Applying fix for undefined SUSFS symbols (KernelSU-Next)..."
  sed -i 's/#ifdef CONFIG_KSU_SUSFS_SPOOF_UNAME/#if 0 \/\* CONFIG_KSU_SUSFS_SPOOF_UNAME Disabled to fix build \*\//' drivers/kernelsu/supercalls.c
  log "SUSFS symbol fix applied for KernelSU-Next."

  if [ "$KVER" == "5.10" ]; then
    log "Applying fix for duplicate symbol __stack_chk_guard (GKI 5.10)..."
    sed -i '/^#if.*CONFIG_STACKPROTECTOR_PER_TASK/c\#if 0 \/\/ Disabled to fix duplicate symbol' drivers/kernelsu/ksu.c
    log "Stack protector fix applied."
  fi

elif [ "$KSU" == "kamisu" ]; then
  log "Setting up KamiSU for KVER $KVER..."
  log "Running KamiSU setup from master branch..."
  curl -LSs "https://raw.githubusercontent.com/kaminarich/KamiSU/refs/heads/master/kernel/setup.sh" | bash -s master

  if [ "$KVER" == "5.10" ]; then
    log "Applying SUSFS patches for GKI 5.10 (KamiSU Method)..."
    SUSFS_BRANCH="gki-android12-5.10"
    clone_susfs_repo "$SUSFS_BRANCH" "sus"
    rm -rf sus/.git
    susfs=sus/kernel_patches
    cp -r "$susfs/fs" .
    cp -r "$susfs/include" .
    cp -r "$susfs/50_add_susfs_in_${SUSFS_BRANCH}.patch" .
    apply_patch_checked "50_add_susfs_in_${SUSFS_BRANCH}.patch" "kamisu-main-susfs-5.10"
    SUSFS_VERSION=$(grep -E '^#define SUSFS_VERSION' ./include/linux/susfs.h | cut -d' ' -f3 | sed 's/"//g')
    config --enable CONFIG_KPM
    config --enable CONFIG_KSU_MULTI_MANAGER_SUPPORT
    config --enable CONFIG_KSU_SUSFS
    log "[✓] KamiSU & SUSFS patched for $KVER."
  else
    config --enable CONFIG_KSU_SUSFS
    log "SUSFS config enabled for $KVER. Applying patches in Standard block..."
  fi
fi

if susfs_included; then
  if [ "$KSU" != "kamisu" ] || ([ "$KSU" == "kamisu" ] && ([ "$KVER" == "6.1" ] || [ "$KVER" == "6.6" ])); then
    log "Applying kernel-side susfs patches (Standard Method)"
    SUSFS_DIR="$WORKDIR/susfs"
    SUSFS_PATCHES="${SUSFS_DIR}/kernel_patches"

    if [ "$KVER" == "6.6" ]; then
      SUSFS_BRANCH=gki-android15-6.6
    elif [ "$KVER" == "6.1" ]; then
      SUSFS_BRANCH=gki-android14-6.1
    elif [ "$KVER" == "5.10" ]; then
      SUSFS_BRANCH=gki-android12-5.10
    fi

    clone_susfs_repo "$SUSFS_BRANCH" "$SUSFS_DIR"

    cp -R "$SUSFS_PATCHES/fs/"* ./fs
    cp -R "$SUSFS_PATCHES/include/"* ./include
    apply_patch_checked "$SUSFS_PATCHES/50_add_susfs_in_${SUSFS_BRANCH}.patch" "susfs-main-patch"

    if [ "$(echo "$LINUX_VERSION_CODE" | head -c4)" -eq 6630 ]; then
      patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/namespace.c_fix.patch" || true
      auto_fix_rejects "namespace.c_fix.patch"
      patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/task_mmu.c_fix.patch" || true
      auto_fix_rejects "task_mmu.c_fix.patch"
    elif [ "$(echo "$LINUX_VERSION_CODE" | head -c4)" -eq 6658 ]; then
      patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/task_mmu.c_fix-k6.6.58.patch" || true
      auto_fix_rejects "task_mmu.c_fix-k6.6.58.patch"
    elif [ "$(echo "$LINUX_VERSION_CODE" | head -c2)" -eq 61 ]; then
      patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/fs_proc_base.c-fix-k6.1.patch" || true
      auto_fix_rejects "fs_proc_base.c-fix-k6.1.patch"
    elif [ "$(echo "$LINUX_VERSION_CODE" | head -c3)" -eq 510 ]; then
      patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/pershoot-susfs-k5.10.patch" || true
      auto_fix_rejects "pershoot-susfs-k5.10.patch"
    fi

    if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
      if [ "$KSU" == "yes" ]; then
        if [ "$KVER" == "6.1" ]; then
          log "Applying manual statfs CRC fix for KernelSU Next GKI 6.1..."
          sed -i '/#include <linux\/susfs_def.h>/i #ifndef __GENKSYMS__' fs/statfs.c
          sed -i '/#include <linux\/susfs_def.h>/a #endif' fs/statfs.c
        else
          apply_patch_checked "$KERNEL_PATCHES/susfs/fix-statfs-crc-mismatch-susfs.patch" "fix-statfs-crc-mismatch-susfs.patch"
        fi
      elif [ "$KSU" == "kamisu" ] && [ "$KVER" == "6.1" ]; then
        log "Applying manual statfs CRC fix for KamiSU GKI 6.1..."
        sed -i '/#include <linux\/susfs_def.h>/i #ifndef __GENKSYMS__' fs/statfs.c
        sed -i '/#include <linux\/susfs_def.h>/a #endif' fs/statfs.c
      fi
    fi

    SUSFS_VERSION=$(grep -E '^#define SUSFS_VERSION' ./include/linux/susfs.h | cut -d' ' -f3 | sed 's/"//g')
    config --enable CONFIG_KSU_SUSFS
  else
    log "Skipping standard SUSFS patch (Handled by KamiSU or logic elsewhere)."
  fi
else
  config --disable CONFIG_KSU_SUSFS
fi

if [ "$TODO" == "kernel" ]; then
  LATEST_COMMIT_HASH=$(git rev-parse --short HEAD)
  if [ "$STATUS" == "BETA" ]; then
    SUFFIX="$LATEST_COMMIT_HASH"
  else
    SUFFIX="${RELEASE}@${LATEST_COMMIT_HASH}"
  fi
  config --set-str CONFIG_LOCALVERSION "-$KERNEL_NAME/$SUFFIX"
  config --disable CONFIG_LOCALVERSION_AUTO
  sed -i 's/echo "+"/# echo "+"/g' scripts/setlocalversion
fi

export KBUILD_BUILD_USER="$USER"
export KBUILD_BUILD_HOST="$HOST"
export KBUILD_BUILD_TIMESTAMP=$(date)
export KCFLAGS="-w"

if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
  MAKE_ARGS=(
    LLVM=1
    ARCH=arm64
    CROSS_COMPILE=aarch64-linux-gnu-
    CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
    -j"$(nproc --all)"
    O="$OUTDIR"
  )
else
  MAKE_ARGS=(
    LLVM=1
    LLVM_IAS=1
    ARCH=arm64
    CROSS_COMPILE=aarch64-linux-gnu-
    CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
    -j"$(nproc --all)"
    O="$OUTDIR"
  )
fi

KERNEL_IMAGE="$OUTDIR/arch/arm64/boot/Image"
MODULE_SYMVERS="$OUTDIR/Module.symvers"
if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
  KMI_CHECK="$WORKDIR/py/kmi-check-6.x.py"
else
  KMI_CHECK="$WORKDIR/py/kmi-check-5.x.py"
fi

text=$(
  cat << EOF
🐧 *Linux Version*: $LINUX_VERSION
📅 *Build Date*: $KBUILD_BUILD_TIMESTAMP
📛 *KernelSU*: ${KSU}
ඞ *SuSFS*: $(susfs_included && echo "$SUSFS_VERSION" || echo "None")
🔰 *Compiler*: $COMPILER_STRING
EOF
)

log "Generating config..."
make "${MAKE_ARGS[@]}" "$KERNEL_DEFCONFIG"

if [ "$DEFCONFIG_TO_MERGE" ]; then
  log "Merging configs..."
  if [ -f "scripts/kconfig/merge_config.sh" ]; then
    for config in $DEFCONFIG_TO_MERGE; do
      make "${MAKE_ARGS[@]}" scripts/kconfig/merge_config.sh "$config"
    done
  else
    error "scripts/kconfig/merge_config.sh does not exist in the kernel source"
  fi
  make "${MAKE_ARGS[@]}" olddefconfig
fi

if [ "$TODO" == "defconfig" ]; then
  log "Uploading defconfig..."
  upload_file "$OUTDIR/.config"
  exit 0
fi

log "Building kernel..."
make "${MAKE_ARGS[@]}"

if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
  "$KMI_CHECK" "$KSRC/android/abi_gki_aarch64.stg" "$MODULE_SYMVERS" || true
else
  "$KMI_CHECK" "$KSRC/android/abi_gki_aarch64.xml" "$MODULE_SYMVERS" || true
fi

log "Applying KPM Patch..."
if [ "$KSU" == "kamisu" ]; then
  cd "$OUTDIR/arch/arm64/boot"
  if [ -f Image ]; then
    echo "✅ Image found, applying KPM patch..."
    curl -LSs "https://github.com/Kingfinik98/SukiSU_patch/raw/refs/heads/main/kpm/patch_linux" -o patch
    chmod 777 patch
    ./patch
    if [ -f oImage ]; then
      mv -f oImage Image
      ls -lh Image
      log "✅ KPM Patch applied successfully."
    else
      log "Error: oImage not found!"
    fi
  else
    log "Warning: Image file not found in $PWD. Skipping KPM patch."
  fi
else
  log "Skipping KPM patch (Not KamiSU variant)."
fi

cd "$WORKDIR"

log "Cloning anykernel from $(simplify_gh_url "$ANYKERNEL_REPO")"
git clone -q --depth=1 "$ANYKERNEL_REPO" -b "$ANYKERNEL_BRANCH" anykernel

if [ "$STATUS" == "BETA" ]; then
  BUILD_DATE=$(date -d "$KBUILD_BUILD_TIMESTAMP" +"%Y%m%d-%H%M")
  AK3_ZIP_NAME=${AK3_ZIP_NAME//BUILD_DATE/$BUILD_DATE}
  AK3_ZIP_NAME=${AK3_ZIP_NAME//-REL/}
  sed -i \
    "s/kernel.string=.*/kernel.string=${KERNEL_NAME} ${LINUX_VERSION} (${BUILD_DATE}) ${VARIANT}/g" \
    "$WORKDIR/anykernel/anykernel.sh"
else
  AK3_ZIP_NAME=${AK3_ZIP_NAME//-BUILD_DATE/}
  AK3_ZIP_NAME=${AK3_ZIP_NAME//REL/$RELEASE}
  sed -i \
    "s/kernel.string=.*/kernel.string=${KERNEL_NAME} ${RELEASE} ${LINUX_VERSION} ${VARIANT}/g" \
    "$WORKDIR/anykernel/anykernel.sh"
fi

cd anykernel
log "Zipping anykernel..."
cp "$KERNEL_IMAGE" .
zip -r9 "$WORKDIR/$AK3_ZIP_NAME" ./*
cd "$OLDPWD"

if [ "$STATUS" != "BETA" ]; then
  echo "BASE_NAME=$KERNEL_NAME-$VARIANT" >> "$GITHUB_ENV"
  mkdir -p "$WORKDIR/artifacts"
  mv "$WORKDIR"/*.zip "$WORKDIR/artifacts"
fi

if [ "$LAST_BUILD" == "true" ] && [ "$STATUS" != "BETA" ]; then
  (
    echo "LINUX_VERSION=$LINUX_VERSION"
    echo "SUSFS_VERSION=$(curl -s https://gitlab.com/simonpunk/susfs4ksu/raw/gki-android15-6.6/kernel_patches/include/linux/susfs.h | grep -E '^#define SUSFS_VERSION' | cut -d' ' -f3 | sed 's/\"//g')"
    echo "KERNEL_NAME=$KERNEL_NAME"
    echo "RELEASE_REPO=$(simplify_gh_url "$GKI_RELEASES_REPO")"
  ) >> "$WORKDIR/artifacts/info.txt"
fi

if [ "$STATUS" == "BETA" ]; then
  upload_file "$WORKDIR/$AK3_ZIP_NAME" "$text"
  upload_file "$WORKDIR/build.log"
else
  send_msg "✅ Build Succeeded for $VARIANT variant."
fi

exit 0
