#!/usr/bin/env bash

if ! command -v log >/dev/null 2>&1; then
  log() { echo "[LOG] $*"; }
fi

if ! command -v error >/dev/null 2>&1; then
  error() { echo "[ERROR] $*" >&2; return 1; }
fi

if ! command -v print_rejects >/dev/null 2>&1; then
  print_rejects() {
    local found=0
    while IFS= read -r -d '' rej; do
      found=1
      echo "============================================"
      echo "REJECTED PATCH HUNKS FOUND:"
      echo "============================================"
      echo "--- FILE: $rej ---"
      cat "$rej"
      echo "--- END: $rej ---"
      echo "============================================"
    done < <(find . -type f -name '*.rej' -print0 2>/dev/null)
    [ "$found" -eq 0 ] && return 0
  }
fi

_list_rej_files() {
  find . -type f -name '*.rej' | sort
}

_has_any_rej() {
  find . -type f -name '*.rej' | grep -q .
}

_fix_camera_patch_rej() {
  local src="drivers/media/v4l2-core/v4l2-ctrls.c"
  local rej="drivers/media/v4l2-core/v4l2-ctrls.c.rej"

  [ -f "$rej" ] || return 1
  [ -f "$src" ] || return 1

  if grep -q 'return ERR_PTR(-ENOENT);' "$src" &&
     ! grep -q 'v4l2_ctrl_handler_free(new_hdl);' "$src"; then
    log "Camera patch already present in ${src}; removing stale reject."
    rm -f "$rej"
    return 0
  fi

  return 1
}

_fix_namespace_rej_61() {
  local src="fs/namespace.c"
  local rej="fs/namespace.c.rej"

  [ -f "$rej" ] || return 1
  [ -f "$src" ] || return 1
  [ "${KVER:-}" = "6.1" ] || return 1

  log "Applying manual namespace.c reject fix for GKI 6.1..."

  if ! head -80 "$src" | grep -q 'susfs_def.h'; then
    local ns_inc_file
    ns_inc_file="$(mktemp)"
    cat > "$ns_inc_file" <<'EOF'
#ifdef CONFIG_KSU_SUSFS_SUS_MOUNT
#include <linux/susfs_def.h>
#endif // #ifdef CONFIG_KSU_SUSFS_SUS_MOUNT
EOF
    sed -i '/#include <linux\/mnt_idmapping.h>/r '"$ns_inc_file" "$src"
    rm -f "$ns_inc_file"
  fi

  if ! grep -q 'static DEFINE_IDA(susfs_mnt_id_ida);' "$src"; then
    local ns_decl_file
    ns_decl_file="$(mktemp)"
    cat > "$ns_decl_file" <<'EOF'

#ifdef CONFIG_KSU_SUSFS_SUS_MOUNT
extern bool susfs_is_current_ksu_domain(void);
extern bool susfs_is_sdcard_android_data_decrypted __read_mostly;

#define CL_COPY_MNT_NS BIT(25) /* used by copy_mnt_ns() */

static DEFINE_IDA(susfs_mnt_id_ida);
static DEFINE_IDA(susfs_mnt_group_ida);

#endif // #ifdef CONFIG_KSU_SUSFS_SUS_MOUNT
EOF
    sed -i '/#include "internal.h"/r '"$ns_decl_file" "$src"
    rm -f "$ns_decl_file"
  fi

  rm -f "$rej"
  log "namespace.c reject fixed."
  return 0
}

_fix_statfs_crc_61() {
  local src="fs/statfs.c"
  local rej="fs/statfs.c.rej"

  [ -f "$rej" ] || return 1
  [ -f "$src" ] || return 1
  [ "${KVER:-}" = "6.1" ] || return 1

  if grep -q '#include <linux/susfs_def.h>' "$src" && ! grep -q '__GENKSYMS__' "$src"; then
    log "Applying manual statfs CRC reject fix for GKI 6.1..."
    sed -i '/#include <linux\/susfs_def.h>/i #ifndef __GENKSYMS__' "$src"
    sed -i '/#include <linux\/susfs_def.h>/a #endif' "$src"
    rm -f "$rej"
    return 0
  fi

  return 1
}

_fix_susfs_rej_510_dynamic() {
  local rej="fs/susfs.c.rej"
  local src="fs/susfs.c"

  [ -f "$rej" ] || return 1
  [ -f "$src" ] || return 1
  [ "${KVER:-}" = "5.10" ] || return 1

  log "fs/susfs.c reject detected on GKI 5.10; applying dynamic merge from reject content..."

  python3 - <<'PY'
from pathlib import Path
import re
import sys

rej_path = Path("fs/susfs.c.rej")
src_path = Path("fs/susfs.c")

rej = rej_path.read_text()
data = src_path.read_text()
orig = data

def fail(msg):
    print(f"[ERROR] {msg}", file=sys.stderr)
    sys.exit(1)

def find_token_line_start(text: str, token: str):
    pos = text.find(token)
    if pos == -1:
        return None
    return text.rfind("\n", 0, pos) + 1

def find_function_bounds_by_token(text: str, token: str):
    pos = text.find(token)
    if pos == -1:
        return None

    start = text.rfind("\n", 0, pos) + 1
    brace = text.find("{", pos)
    if brace == -1:
        return None

    depth = 0
    i = brace
    while i < len(text):
        ch = text[i]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return (start, i + 1)
        i += 1
    return None

def insert_before(text: str, idx: int, block: str):
    return text[:idx] + block + text[idx:]

def replace_range(text: str, start: int, end: int, block: str):
    return text[:start] + block + text[end:]

want_uname_owner = "susfs_uname_owner" in rej
want_uname_helpers = "susfs_uname_is_active" in rej or "susfs_set_uname_from_kernel" in rej
want_uname_logic = "susfs_uname_owner = false;" in rej or "susfs_uname_owner = true;" in rej
want_avc_logic = "ksu_avc_spoof_susfs_on();" in rej or "old_enabled = susfs_is_avc_log_spoofing_enabled;" in rej

uname_bounds = find_function_bounds_by_token(data, "susfs_set_uname(")
if (want_uname_owner or want_uname_helpers or want_uname_logic) and not uname_bounds:
    fail("dynamic merge failed: susfs_set_uname function not found")

avc_bounds = find_function_bounds_by_token(data, "susfs_set_avc_log_spoofing(")
if want_avc_logic and not avc_bounds:
    fail("dynamic merge failed: susfs_set_avc_log_spoofing function not found")

# Insert owner flag + helper functions immediately before susfs_set_uname()
# This avoids relying on susfs_my_uname_init() position in source.
if want_uname_owner and "susfs_uname_owner" not in data:
    start = uname_bounds[0]
    data = insert_before(
        data,
        start,
        'static bool susfs_uname_owner; // true = spoof on (non-default)\n'
    )
    uname_bounds = find_function_bounds_by_token(data, "susfs_set_uname(")
    if not uname_bounds:
        fail("dynamic merge failed: susfs_set_uname disappeared after owner insertion")

if want_uname_helpers and "bool susfs_uname_is_active(void)" not in data:
    if "susfs_my_uname_init(" not in data:
        helper_init = r'''static void susfs_my_uname_init(void)
{
	memset(&my_uname, 0, sizeof(my_uname));
}

'''
        data = insert_before(data, uname_bounds[0], helper_init)
        uname_bounds = find_function_bounds_by_token(data, "susfs_set_uname(")
        if not uname_bounds:
            fail("dynamic merge failed: susfs_set_uname disappeared after init insertion")

    helper_block = r'''// Return if susfs owns (non-default)
bool susfs_uname_is_active(void)
{
	return susfs_uname_owner;
}
EXPORT_SYMBOL_GPL(susfs_uname_is_active);

// Updates spoof buffer (called from supercalls (determine ownership))
int susfs_set_uname_from_kernel(const char *release, const char *version)
{
	unsigned long flags;

	spin_lock_irqsave(&susfs_spin_lock_set_uname, flags);

	if (!release || !release[0]) {
		strncpy(my_uname.release, utsname()->release, __NEW_UTS_LEN);
	} else {
		strncpy(my_uname.release, release, __NEW_UTS_LEN);
	}

	if (!version || !version[0]) {
		strncpy(my_uname.version, utsname()->version, __NEW_UTS_LEN);
	} else {
		strncpy(my_uname.version, version, __NEW_UTS_LEN);
	}

	spin_unlock_irqrestore(&susfs_spin_lock_set_uname, flags);

	SUSFS_LOGI("kernel-set spoofed release: '%s', version: '%s'\n",
			my_uname.release, my_uname.version);

	return 0;
}
EXPORT_SYMBOL_GPL(susfs_set_uname_from_kernel);

'''
    data = insert_before(data, uname_bounds[0], helper_block)
    uname_bounds = find_function_bounds_by_token(data, "susfs_set_uname(")
    if not uname_bounds:
        fail("dynamic merge failed: susfs_set_uname disappeared after helper insertion")

if want_uname_logic and "susfs_uname_owner = false;" not in data:
    new_func = r'''void susfs_set_uname(void __user **user_info) {
	struct st_susfs_uname info = {0};

	if (copy_from_user(&info, *user_info, sizeof(info))) {
		info.err = 1;
		goto out_copy_to_user;
	}

	spin_lock(&susfs_spin_lock_set_uname);

	// SuSFS spoof off (default/default); clear buffer and release ownership
	if (!strcmp(info.release, "default") && !strcmp(info.version, "default")) {
		susfs_my_uname_init();
		susfs_uname_owner = false;
	} else {
		// SuSFS spoof on; owns, update buffer
		susfs_uname_owner = true;
		// disregard toolkit

		if (!strcmp(info.release, "default"))
			strncpy(my_uname.release, utsname()->release, __NEW_UTS_LEN);
		else
			strncpy(my_uname.release, info.release, __NEW_UTS_LEN);

		if (!strcmp(info.version, "default"))
			strncpy(my_uname.version, utsname()->version, __NEW_UTS_LEN);
		else
			strncpy(my_uname.version, info.version, __NEW_UTS_LEN);
	}

	spin_unlock(&susfs_spin_lock_set_uname);
	SUSFS_LOGI("setting spoofed release: '%s', version: '%s'\n",
				my_uname.release, my_uname.version);
	info.err = 0;

out_copy_to_user:
	if (copy_to_user(*user_info, &info, sizeof(info)))
		pr_err("susfs: failed copying uname result back to userspace\n");
}'''
    data = replace_range(data, uname_bounds[0], uname_bounds[1], new_func)

if want_avc_logic and "ksu_avc_spoof_susfs_on();" not in data:
    avc_bounds = find_function_bounds_by_token(data, "susfs_set_avc_log_spoofing(")
    if not avc_bounds:
        fail("dynamic merge failed: susfs_set_avc_log_spoofing function not found on rewrite pass")

    new_func = r'''void susfs_set_avc_log_spoofing(void __user **user_info) {
	struct st_susfs_avc_log_spoofing info = {0};
	bool old_enabled = false;

	if (copy_from_user(&info, *user_info, sizeof(info))) {
		info.err = 1;
		goto out_copy_to_user;
	}

	spin_lock(&susfs_spin_lock_set_avc_log_spoofing);
	old_enabled = susfs_is_avc_log_spoofing_enabled;
	susfs_is_avc_log_spoofing_enabled = info.enabled;
	spin_unlock(&susfs_spin_lock_set_avc_log_spoofing);

	if (info.enabled && !old_enabled) {
		ksu_avc_spoof_susfs_on();
	}

	SUSFS_LOGI("susfs_is_avc_log_spoofing_enabled: %d\n", info.enabled);
	info.err = 0;
out_copy_to_user:
	if (copy_to_user(*user_info, &info, sizeof(info)))
		pr_err("susfs: failed copying avc log spoof result back to userspace\n");
}'''
    data = replace_range(data, avc_bounds[0], avc_bounds[1], new_func)

# Verification
if want_uname_owner and "susfs_uname_owner" not in data:
    fail("dynamic merge verification failed: susfs_uname_owner missing")
if want_uname_helpers and "susfs_set_uname_from_kernel" not in data:
    fail("dynamic merge verification failed: susfs_set_uname_from_kernel missing")
if want_uname_logic and "susfs_uname_owner = false;" not in data:
    fail("dynamic merge verification failed: updated susfs_set_uname logic missing")
if want_avc_logic and "ksu_avc_spoof_susfs_on();" not in data:
    fail("dynamic merge verification failed: updated avc spoof logic missing")

if data == orig:
    fail("dynamic merge made no changes")

src_path.write_text(data)
print("[OK] fs/susfs.c dynamic merge applied from reject content")
PY

  local rc=$?
  if [ "$rc" -ne 0 ]; then
    print_rejects
    return 1
  fi

  rm -f "$rej"
  log "fs/susfs.c reject fixed by dynamic merge."
  return 0
}

_auto_fix_one_rej() {
  local rej="$1"

  case "$rej" in
    ./drivers/media/v4l2-core/v4l2-ctrls.c.rej|drivers/media/v4l2-core/v4l2-ctrls.c.rej)
      _fix_camera_patch_rej
      ;;
    ./fs/namespace.c.rej|fs/namespace.c.rej)
      _fix_namespace_rej_61
      ;;
    ./fs/statfs.c.rej|fs/statfs.c.rej)
      _fix_statfs_crc_61
      ;;
    ./fs/susfs.c.rej|fs/susfs.c.rej)
      _fix_susfs_rej_510_dynamic
      ;;
    *)
      return 1
      ;;
  esac
}

auto_fix_rejects() {
  local context="${1:-unknown}"
  local failed=0
  local rej

  if ! _has_any_rej; then
    return 0
  fi

  log "Reject detected after: ${context}. Trying auto-fix..."

  while IFS= read -r rej; do
    [ -z "$rej" ] && continue
    if _auto_fix_one_rej "$rej"; then
      log "Auto-fix handled: $rej"
    else
      log "No auto-fix rule for: $rej"
      failed=1
    fi
  done < <(_list_rej_files)

  if _has_any_rej; then
    failed=1
  fi

  if [ "$failed" -ne 0 ]; then
    print_rejects
    error "Unhandled patch reject(s) remain after: ${context}"
    return 1
  fi

  return 0
}

apply_patch_checked() {
  local patch_file="$1"
  local context="${2:-$(basename "$patch_file")}"
  local tmp_log

  [ -f "$patch_file" ] || {
    error "Patch file not found: $patch_file"
    return 1
  }

  tmp_log="$(mktemp)"

  patch -p1 --forward -N < "$patch_file" 2>&1 | tee "$tmp_log" || true

  if grep -Eq 'FAILED|saving rejects|Reversed \(or previously applied\) patch detected' "$tmp_log" || _has_any_rej; then
    auto_fix_rejects "$context" || {
      rm -f "$tmp_log"
      return 1
    }
  fi

  rm -f "$tmp_log"
  return 0
}
