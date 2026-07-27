#!/usr/bin/env bash

################################################################################
# KamiSU Kernel Build System - Unified Build Script
# Supports: Android 12 (5.10), Android 14 (6.1), Android 15 (6.6)
# Author: kaminarich
# License: GPLv2
################################################################################

set -euo pipefail

# ============================================================================
# CONFIGURATION & CONSTANTS
# ============================================================================

WORKDIR="$(pwd)"
BUILD_SCRIPT_VERSION="2.0"

# Default kernel version (can be overridden via CLI)
KVER="${KVER:-6.6}"

# Release versions by kernel
declare -A RELEASE_MAP=(
    ["6.6"]="v0.3"
    ["6.1"]="v0.1"
    ["5.10"]="v0.3"
)

# Kernel repo configuration
declare -A KERNEL_REPOS=(
    ["6.6"]="https://github.com/ramabondanp/android_kernel_common-6.6.git"
    ["6.1"]="https://github.com/ramabondanp/android_kernel_common-6.1.git"
    ["5.10"]="https://github.com/ramabondanp/android_kernel_common-5.10.git"
)

declare -A KERNEL_BRANCHES=(
    ["6.6"]="android15-6.6-staging"
    ["6.1"]="android14-6.1"
    ["5.10"]="android12-5.10-staging"
)

declare -A SUSFS_BRANCHES=(
    ["6.6"]="gki-android15-6.6"
    ["6.1"]="gki-android14-6.1"
    ["5.10"]="gki-android12-5.10"
)

# Build configuration
KERNEL_NAME="Aetherium3.6-Eclipse"
USER="kaminarich"
HOST="KamiSU"
TIMEZONE="Asia/Jakarta"
KERNEL_DEFCONFIG="gki_defconfig"
ANYKERNEL_REPO="https://github.com/kaminarich/AnyKernel3"
ANYKERNEL_BRANCH="master"
GKI_RELEASES_REPO="https://github.com/kaminarich/gki-builder"
DEFCONFIG_TO_MERGE=""

# Clang configuration
CLANG_URL="${CLANG_URL:-https://github.com/greenforce-project/greenforce_clang/releases/download/20260210/gf-clang-23.0.0-20260210.tar.gz}"
CLANG_BRANCH=""

# Output directories
OUTDIR="$WORKDIR/out"
KSRC="$WORKDIR/ksrc"
KERNEL_PATCHES="$WORKDIR/kernel-patches"
CLANG_DIR="$WORKDIR/clang"
CLANG_BIN="${CLANG_DIR}/bin"
GAS_DIR="$WORKDIR/gas"

# Naming
AK3_ZIP_NAME="$KERNEL_NAME-REL-KVER-VARIANT-BUILD_DATE.zip"

# ============================================================================
# INITIALIZATION
# ============================================================================

# Setup logging
exec > >(tee "$WORKDIR/build.log") 2>&1
trap 'error "Failed at line $LINENO [$BASH_COMMAND]"' ERR

# Load utility functions
source "$WORKDIR/functions.sh"
source "$WORKDIR/patch-auto-fix.sh"

# ============================================================================
# COMMAND-LINE PARSING
# ============================================================================

show_usage() {
    cat << 'EOF'
Usage: ./build-kamisu.sh [OPTIONS]

Supported Kernel Versions:
  5.10    - Android 12 (GKI)
  6.1     - Android 14 (GKI)
  6.6     - Android 15 (GKI) [default]

Options:
  -v, --version VERSION    Kernel version (5.10, 6.1, 6.6) [default: 6.6]
  -k, --ksu [yes|kamisu|no]  KernelSU mode (default: yes)
  -s, --susfs [true|false]   Enable SUSFS (default: true)
  -c, --clang URL            Custom Clang URL
  -t, --todo [kernel|defconfig]  Build target (default: kernel)
  -st, --status [BETA|RELEASE]   Build status (default: RELEASE)
  -l, --last-build [true|false]  Is this the last build? (default: false)
  -h, --help                 Show this help message
  -x, --expert               Expert mode (skip confirmations)

Examples:
  # Build GKI 6.6 with KernelSU (default)
  ./build-kamisu.sh -v 6.6

  # Build GKI 5.10 with KamiSU + SUSFS
  ./build-kamisu.sh -v 5.10 -k kamisu -s true

  # Build GKI 6.1 without KernelSU (VNL)
  ./build-kamisu.sh -v 6.1 -k no

  # Expert mode (non-interactive)
  ./build-kamisu.sh -v 6.6 -x

EOF
    exit "${1:-0}"
}

# Parse command-line arguments
EXPERT_MODE=0
KSU="${KSU:-yes}"
KSU_SUSFS="${KSU_SUSFS:-true}"
TODO="${TODO:-kernel}"
STATUS="${STATUS:-RELEASE}"
LAST_BUILD="${LAST_BUILD:-false}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -v|--version)
            KVER="$2"
            shift 2
            ;;
        -k|--ksu)
            KSU="$2"
            shift 2
            ;;
        -s|--susfs)
            KSU_SUSFS="$2"
            shift 2
            ;;
        -c|--clang)
            CLANG_URL="$2"
            shift 2
            ;;
        -t|--todo)
            TODO="$2"
            shift 2
            ;;
        -st|--status)
            STATUS="$2"
            shift 2
            ;;
        -l|--last-build)
            LAST_BUILD="$2"
            shift 2
            ;;
        -x|--expert)
            EXPERT_MODE=1
            shift
            ;;
        -h|--help)
            show_usage 0
            ;;
        *)
            log "Unknown option: $1"
            show_usage 1
            ;;
    esac
done

# ============================================================================
# VALIDATION
# ============================================================================

validate_config() {
    local errors=()

    # Validate kernel version
    if [[ ! -v KERNEL_REPOS[$KVER] ]]; then
        errors+=("Invalid KVER: $KVER. Supported: 5.10, 6.1, 6.6")
    fi

    # Validate KSU option
    if [[ ! "$KSU" =~ ^(yes|kamisu|no)$ ]]; then
        errors+=("Invalid KSU option: $KSU. Must be: yes, kamisu, or no")
    fi

    # Validate SUSFS option
    if [[ ! "$KSU_SUSFS" =~ ^(true|false)$ ]]; then
        errors+=("Invalid KSU_SUSFS option: $KSU_SUSFS. Must be: true or false")
    fi

    # Validate TODO
    if [[ ! "$TODO" =~ ^(kernel|defconfig)$ ]]; then
        errors+=("Invalid TODO: $TODO. Must be: kernel or defconfig")
    fi

    # Validate STATUS
    if [[ ! "$STATUS" =~ ^(BETA|RELEASE)$ ]]; then
        errors+=("Invalid STATUS: $STATUS. Must be: BETA or RELEASE")
    fi

    if [[ ${#errors[@]} -gt 0 ]]; then
        for error_msg in "${errors[@]}"; do
            log "❌ $error_msg"
        done
        exit 1
    fi
}

display_config() {
    local banner="
╔════════════════════════════════════════════════════════════╗
║          KamiSU Kernel Build Configuration                 ║
╚════════════════════════════════════════════════════════════╝
"
    echo "$banner"
    echo "📦 Build Version: $BUILD_SCRIPT_VERSION"
    echo "🐧 Kernel Version: $KVER"
    echo "📛 KernelSU Mode: $KSU"
    echo "ඞ SUSFS Enabled: $KSU_SUSFS"
    echo "🔨 Build Target: $TODO"
    echo "🏷️  Status: $STATUS"
    echo "⏱️  Last Build: $LAST_BUILD"
    echo "🛠️  Clang: $(echo "$CLANG_URL" | grep -o '[^/]*$')"
    echo "📂 Working Dir: $WORKDIR"
    echo ""
}

confirm_proceed() {
    if [[ $EXPERT_MODE -eq 1 ]]; then
        return 0
    fi

    local response
    read -p "Proceed with build? (y/N): " -r response
    [[ "$response" =~ ^[yY]$ ]] && return 0 || exit 1
}

# ============================================================================
# ENVIRONMENT SETUP
# ============================================================================

setup_environment() {
    log "🔧 Setting up build environment..."

    # Set timezone
    sudo -n timedatectl set-timezone "$TIMEZONE" 2>/dev/null || export TZ="$TIMEZONE"

    # Get release version
    RELEASE="${RELEASE_MAP[$KVER]}"

    # Get kernel repository configuration
    KERNEL_REPO="${KERNEL_REPOS[$KVER]}"
    KERNEL_BRANCH="${KERNEL_BRANCHES[$KVER]}"

    export KVER KSU KSU_SUSFS TODO STATUS LAST_BUILD
}

# ============================================================================
# KERNEL SOURCE & CLANG SETUP
# ============================================================================

clone_kernel_source() {
    log "📥 Cloning kernel source from $(simplify_gh_url "$KERNEL_REPO")"
    git clone -q --depth=1 "$KERNEL_REPO" -b "$KERNEL_BRANCH" "$KSRC"

    cd "$KSRC"
    LINUX_VERSION=$(make kernelversion)
    LINUX_VERSION_CODE=${LINUX_VERSION//./}
    DEFCONFIG_FILE=$(find ./arch/arm64/configs -name "$KERNEL_DEFCONFIG")
    
    log "✅ Kernel version: $LINUX_VERSION"
}

apply_device_specific_patches() {
    log "🔨 Applying device-specific patches..."

    if [ "$KVER" == "5.10" ]; then
        log "📸 Applying Infinix GT 20 Pro Camera Fix..."
        curl -L "https://github.com/ramabondanp/android_kernel_common-5.10/commit/4fe04b60009e.patch" -o infinix_cam.patch
        apply_patch_checked "infinix_cam.patch" "infinix-camera-fix" || log "⚠️  Camera patch skipped"
        rm -f infinix_cam.patch
    fi

    if [ "$KVER" == "6.1" ]; then
        log "📡 Applying WiFi SM8650 patch..."
        curl -LSs https://github.com/OnePlus-12-Development/android_kernel_qcom_sm8650/commit/3e0cb08.patch -o wifi_sm8650.patch
        apply_patch_checked "wifi_sm8650.patch" "wifi-sm8650-fix" || log "⚠️  WiFi patch skipped"
        rm -f wifi_sm8650.patch
    fi
}

inject_ksu_configs() {
    log "💉 Injecting custom KSU & SuSFS configs..."
    wget -qO Inject_500hz.sh https://raw.githubusercontent.com/kaminarich/build-kamisu/refs/heads/6.x/inject_ksu/Inject_500hz.sh
    bash Inject_500hz.sh
    rm -f Inject_500hz.sh

    wget -qO inject.sh https://raw.githubusercontent.com/kaminarich/build-kamisu/refs/heads/6.x/inject_ksu/gki_defconfig.sh
    bash inject.sh
    rm -f inject.sh

    log "✅ KSU configs injected"
}

download_clang() {
    log "🔽 Downloading Clang toolchain..."
    
    if [ -z "$CLANG_BRANCH" ]; then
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
                error "Unsupported file format for Clang"
                ;;
        esac
        
        rm -f clang-archive

        # Flatten single-directory extraction
        if [ "$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type d | wc -l)" -eq 1 ] \
            && [ "$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type f | wc -l)" -eq 0 ]; then
            local SINGLE_DIR=$(find "$CLANG_DIR" -mindepth 1 -maxdepth 1 -type d)
            mv "$SINGLE_DIR"/* "$CLANG_DIR/"
            rm -rf "$SINGLE_DIR"
        fi
    else
        log "🔽 Cloning Clang..."
        git clone --depth=1 -q "$CLANG_URL" -b "$CLANG_BRANCH" "$CLANG_DIR"
    fi

    log "✅ Clang ready"
}

download_gas() {
    log "📥 Cloning GNU Assembler..."
    git clone --depth=1 -q \
        https://android.googlesource.com/platform/prebuilts/gas/linux-x86 \
        -b main \
        "$GAS_DIR"
    log "✅ GNU Assembler ready"
}

setup_toolchain() {
    download_clang
    download_gas
    
    export PATH="${CLANG_BIN}:${GAS_DIR}:$PATH"
    
    COMPILER_STRING=$(clang -v 2>&1 | head -n 1 | sed 's/(https..*//' | sed 's/ version//')
    log "🔰 Compiler: $COMPILER_STRING"
}

# ============================================================================
# KERNELSU & SUSFS SETUP
# ============================================================================

setup_kernelsu() {
    log "⚙️  Setting up KernelSU..."
    
    # Remove existing KernelSU drivers
    for KSU_PATH in drivers/staging/kernelsu drivers/kernelsu KernelSU KernelSU-Next; do
        if [ -d "$KSU_PATH" ]; then
            log "Removing $KSU_PATH..."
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

    log "Applying undefined SUSFS symbols fix..."
    sed -i 's/#ifdef CONFIG_KSU_SUSFS_SPOOF_UNAME/#if 0 \/\* CONFIG_KSU_SUSFS_SPOOF_UNAME Disabled to fix build \*\//' drivers/kernelsu/supercalls.c

    if [ "$KVER" == "5.10" ]; then
        log "Applying __stack_chk_guard fix for GKI 5.10..."
        sed -i '/^#if.*CONFIG_STACKPROTECTOR_PER_TASK/c\#if 0 \/\/ Disabled to fix duplicate symbol' drivers/kernelsu/ksu.c
    fi

    log "✅ KernelSU configured"
}

setup_kamisu() {
    log "⚙️  Setting up KamiSU..."
    
    curl -LSs "https://raw.githubusercontent.com/kaminarich/KamiSU/refs/heads/master/kernel/setup.sh" | bash -s master

    if [ "$KVER" == "5.10" ]; then
        log "Patching SUSFS for GKI 5.10 (KamiSU)..."
        local SUSFS_BRANCH="gki-android12-5.10"
        clone_susfs_repo "$SUSFS_BRANCH" "sus"
        rm -rf sus/.git
        local susfs=sus/kernel_patches
        cp -r "$susfs/fs" .
        cp -r "$susfs/include" .
        cp -r "$susfs/50_add_susfs_in_${SUSFS_BRANCH}.patch" .
        apply_patch_checked "50_add_susfs_in_${SUSFS_BRANCH}.patch" "kamisu-main-susfs-5.10"
        SUSFS_VERSION=$(grep -E '^#define SUSFS_VERSION' ./include/linux/susfs.h | cut -d' ' -f3 | sed 's/"//g')
        config --enable CONFIG_KPM
        config --enable CONFIG_KSU_MULTI_MANAGER_SUPPORT
        config --enable CONFIG_KSU_SUSFS
        log "✅ KamiSU & SUSFS patched for $KVER"
    else
        config --enable CONFIG_KSU_SUSFS
        log "SUSFS config enabled; patches in standard block"
    fi
}

setup_susfs_standard() {
    log "⚙️  Setting up SUSFS (Standard)..."
    
    if [ "$KSU" != "kamisu" ] || ([ "$KSU" == "kamisu" ] && ([ "$KVER" == "6.1" ] || [ "$KVER" == "6.6" ])); then
        local SUSFS_DIR="$WORKDIR/susfs"
        local SUSFS_PATCHES="${SUSFS_DIR}/kernel_patches"
        local SUSFS_BRANCH="${SUSFS_BRANCHES[$KVER]}"

        log "Cloning SUSFS for branch $SUSFS_BRANCH..."
        clone_susfs_repo "$SUSFS_BRANCH" "$SUSFS_DIR"

        cp -R "$SUSFS_PATCHES/fs/"* ./fs
        cp -R "$SUSFS_PATCHES/include/"* ./include
        apply_patch_checked "$SUSFS_PATCHES/50_add_susfs_in_${SUSFS_BRANCH}.patch" "susfs-main-patch"

        # Version-specific fixes
        local VERSION_PREFIX=$(echo "$LINUX_VERSION_CODE" | head -c4)
        if [ "$VERSION_PREFIX" -eq 6630 ]; then
            patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/namespace.c_fix.patch" || true
            auto_fix_rejects "namespace.c_fix.patch"
            patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/task_mmu.c_fix.patch" || true
            auto_fix_rejects "task_mmu.c_fix.patch"
        elif [ "$VERSION_PREFIX" -eq 6658 ]; then
            patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/task_mmu.c_fix-k6.6.58.patch" || true
            auto_fix_rejects "task_mmu.c_fix-k6.6.58.patch"
        elif [ "$(echo "$LINUX_VERSION_CODE" | head -c2)" -eq 61 ]; then
            patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/fs_proc_base.c-fix-k6.1.patch" || true
            auto_fix_rejects "fs_proc_base.c-fix-k6.1.patch"
        elif [ "$(echo "$LINUX_VERSION_CODE" | head -c3)" -eq 510 ]; then
            patch -p1 --forward -N < "$KERNEL_PATCHES/susfs/pershoot-susfs-k5.10.patch" || true
            auto_fix_rejects "pershoot-susfs-k5.10.patch"
        fi

        # CRC fixes
        if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
            if [ "$KSU" == "yes" ]; then
                if [ "$KVER" == "6.1" ]; then
                    log "Applying manual statfs CRC fix for GKI 6.1..."
                    sed -i '/#include <linux\/susfs_def.h>/i #ifndef __GENKSYMS__' fs/statfs.c
                    sed -i '/#include <linux\/susfs_def.h>/a #endif' fs/statfs.c
                else
                    apply_patch_checked "$KERNEL_PATCHES/susfs/fix-statfs-crc-mismatch-susfs.patch" "fix-statfs-crc"
                fi
            fi
        fi

        SUSFS_VERSION=$(grep -E '^#define SUSFS_VERSION' ./include/linux/susfs.h | cut -d' ' -f3 | sed 's/"//g')
        config --enable CONFIG_KSU_SUSFS
        log "✅ SUSFS configured"
    fi
}

# ============================================================================
# KERNEL CONFIGURATION & BUILD
# ============================================================================

configure_kernel() {
    log "⚙️  Configuring kernel..."

    # Set localversion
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

    # Export build variables
    export KBUILD_BUILD_USER="$USER"
    export KBUILD_BUILD_HOST="$HOST"
    export KBUILD_BUILD_TIMESTAMP=$(date)
    export KCFLAGS="-w"

    # Setup MAKE_ARGS based on kernel version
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
}

build_kernel() {
    log "🔨 Building kernel..."
    
    # Generate config
    log "Generating .config..."
    make "${MAKE_ARGS[@]}" "$KERNEL_DEFCONFIG"

    if [ "$DEFCONFIG_TO_MERGE" ]; then
        log "Merging configs..."
        if [ -f "scripts/kconfig/merge_config.sh" ]; then
            for config in $DEFCONFIG_TO_MERGE; do
                make "${MAKE_ARGS[@]}" scripts/kconfig/merge_config.sh "$config"
            done
            make "${MAKE_ARGS[@]}" olddefconfig
        fi
    fi

    # Early exit for defconfig-only builds
    if [ "$TODO" == "defconfig" ]; then
        log "Uploading defconfig..."
        upload_file "$OUTDIR/.config"
        exit 0
    fi

    # Build
    log "Compiling kernel..."
    make "${MAKE_ARGS[@]}"

    # KMI verification
    KERNEL_IMAGE="$OUTDIR/arch/arm64/boot/Image"
    MODULE_SYMVERS="$OUTDIR/Module.symvers"
    
    if [ "$(echo "$LINUX_VERSION_CODE" | head -c1)" -eq 6 ]; then
        KMI_CHECK="$WORKDIR/py/kmi-check-6.x.py"
        "$KMI_CHECK" "$KSRC/android/abi_gki_aarch64.stg" "$MODULE_SYMVERS" || true
    else
        KMI_CHECK="$WORKDIR/py/kmi-check-5.x.py"
        "$KMI_CHECK" "$KSRC/android/abi_gki_aarch64.xml" "$MODULE_SYMVERS" || true
    fi

    log "✅ Kernel built successfully"
}

apply_kpm_patch() {
    if [ "$KSU" != "kamisu" ]; then
        return 0
    fi

    log "🔨 Applying KPM Patch..."
    cd "$OUTDIR/arch/arm64/boot"
    
    if [ -f Image ]; then
        echo "✅ Image found, applying KPM patch..."
        curl -LSs "https://github.com/Kingfinik98/SukiSU_patch/raw/refs/heads/main/kpm/patch_linux" -o patch
        chmod 777 patch
        ./patch
        
        if [ -f oImage ]; then
            mv -f oImage Image
            ls -lh Image
            log "✅ KPM Patch applied"
        else
            log "⚠️  oImage not found, skipping KPM patch"
        fi
    else
        log "⚠️  Image not found, skipping KPM patch"
    fi

    cd "$WORKDIR"
}

# ============================================================================
# FLASHABLE ZIP CREATION
# ============================================================================

create_flashable_zip() {
    log "📦 Creating flashable zip..."

    # Set kernel variant
    case "$KSU" in
        "yes") VARIANT="KSU" ;;
        "kamisu") VARIANT="KamiSU" ;;
        "no") VARIANT="VNL" ;;
    esac
    susfs_included && VARIANT+="+SuSFS"

    # Update zip name
    AK3_ZIP_NAME=${AK3_ZIP_NAME//KVER/$LINUX_VERSION}
    AK3_ZIP_NAME=${AK3_ZIP_NAME//VARIANT/$VARIANT}

    # Clone AnyKernel
    log "Cloning AnyKernel3..."
    git clone -q --depth=1 "$ANYKERNEL_REPO" -b "$ANYKERNEL_BRANCH" anykernel

    # Update kernel string
    if [ "$STATUS" == "BETA" ]; then
        BUILD_DATE=$(date -d "$KBUILD_BUILD_TIMESTAMP" +"%Y%m%d-%H%M")
        AK3_ZIP_NAME=${AK3_ZIP_NAME//BUILD_DATE/$BUILD_DATE}
        AK3_ZIP_NAME=${AK3_ZIP_NAME//-REL/}
        sed -i "s/kernel.string=.*/kernel.string=${KERNEL_NAME} ${LINUX_VERSION} (${BUILD_DATE}) ${VARIANT}/g" \
            "$WORKDIR/anykernel/anykernel.sh"
    else
        AK3_ZIP_NAME=${AK3_ZIP_NAME//-BUILD_DATE/}
        AK3_ZIP_NAME=${AK3_ZIP_NAME//REL/$RELEASE}
        sed -i "s/kernel.string=.*/kernel.string=${KERNEL_NAME} ${RELEASE} ${LINUX_VERSION} ${VARIANT}/g" \
            "$WORKDIR/anykernel/anykernel.sh"
    fi

    # Create zip
    cd anykernel
    log "Creating $AK3_ZIP_NAME..."
    cp "$KERNEL_IMAGE" .
    zip -r9 "$WORKDIR/$AK3_ZIP_NAME" ./*
    cd "$OLDPWD"

    log "✅ Flashable zip created: $AK3_ZIP_NAME"
}

finalize_build() {
    if [ "$STATUS" != "BETA" ]; then
        echo "BASE_NAME=$KERNEL_NAME-$VARIANT" >> "$GITHUB_ENV"
        mkdir -p "$WORKDIR/artifacts"
        mv "$WORKDIR"/*.zip "$WORKDIR/artifacts"
    fi

    if [ "$LAST_BUILD" == "true" ] && [ "$STATUS" != "BETA" ]; then
        (
            echo "LINUX_VERSION=$LINUX_VERSION"
            echo "SUSFS_VERSION=$(curl -s https://gitlab.com/simonpunk/susfs4ksu/raw/gki-android15-6.6/kernel_patches/include/linux/susfs.h | grep -E '^#define SUSFS_VERSION' | cut -d' ' -f3 | sed 's/"//g')"
            echo "KERNEL_NAME=$KERNEL_NAME"
            echo "RELEASE_REPO=$(simplify_gh_url "$GKI_RELEASES_REPO")"
        ) >> "$WORKDIR/artifacts/info.txt"
    fi
}

# ============================================================================
# MAIN EXECUTION
# ============================================================================

main() {
    validate_config
    display_config
    confirm_proceed

    setup_environment
    clone_kernel_source
    cd "$KSRC"

    apply_device_specific_patches
    inject_ksu_configs
    cd "$WORKDIR"

    setup_toolchain

    cd "$KSRC"

    # KernelSU/KamiSU setup
    if ksu_included; then
        if [ "$KSU" == "yes" ]; then
            setup_kernelsu
        elif [ "$KSU" == "kamisu" ]; then
            setup_kamisu
        fi
    fi

    # SUSFS setup
    if susfs_included; then
        setup_susfs_standard
    else
        config --disable CONFIG_KSU_SUSFS
    fi

    # Build
    cd "$WORKDIR"
    configure_kernel
    cd "$KSRC"
    build_kernel
    apply_kpm_patch

    # Package
    cd "$WORKDIR"
    create_flashable_zip
    finalize_build

    log "✅ Build completed successfully!"
    if [ "$STATUS" == "BETA" ]; then
        upload_file "$WORKDIR/$AK3_ZIP_NAME" "Build Info"
        upload_file "$WORKDIR/build.log"
    else
        send_msg "✅ Build Succeeded for $VARIANT variant."
    fi
}

# ============================================================================
# EXECUTE
# ============================================================================

main "$@"
exit 0