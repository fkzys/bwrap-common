# Copyright (C) 2026 fkzys <fkzys@proton.me>
#                    https://github.com/fkzys/bwrap-common
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

section "bwrap_fuse_rw"

FUSE_FAKEBIN="${TMPDIR_TEST}/fuse-fakebin"
mkdir -p "$FUSE_FAKEBIN"
cat > "${FUSE_FAKEBIN}/fuse-overlayfs" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_FUSE_LOG:?}"
mkdir -p "${@: -1}"
exit "${FAKE_FUSE_RC:-0}"
EOF
cat > "${FUSE_FAKEBIN}/fusermount3" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_UMOUNT_LOG:?}"
case "${1:-}" in
    -uz) exit "${FAKE_UMOUNT_LAZY_RC:-0}" ;;
    *) exit "${FAKE_UMOUNT_RC:-0}" ;;
esac
EOF
cat > "${FUSE_FAKEBIN}/mountpoint" << 'EOF'
#!/usr/bin/env bash
exit "${FAKE_MOUNTPOINT_RC:-1}"
EOF
chmod +x "${FUSE_FAKEBIN}"/*

FUSE_LOG="${TMPDIR_TEST}/fuse-overlayfs.log"
UMOUNT_LOG="${TMPDIR_TEST}/fusermount.log"

D1=$(mktemp -d "${TMPDIR_TEST}/rw1.XXXXXX")
D2=$(mktemp -d "${TMPDIR_TEST}/rw2.XXXXXX")
R1=$(realpath -e -- "$D1")
R2=$(realpath -e -- "$D2")
: > "$FUSE_LOG"
: > "$UMOUNT_LOG"

# Throwaway (tmpfs) mode: "tmpfs"/"no"/"none"/empty uses a temporary tree.
F=()
PATH="${FUSE_FAKEBIN}:${PATH}" TMPDIR="$TMPDIR_TEST" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw F tmpfs "$D1" "$D2"
F_RC=$?
[[ $F_RC -eq 0 ]] && ok "mounts every directory" || fail "bwrap_fuse_rw returned $F_RC"
[[ ${#F[@]} -eq 6 ]] && ok "appends one --bind per directory" || fail "unexpected argument count ${#F[@]}"

if [[ ${#F[@]} -eq 6 &&
      "${F[0]}" == "--bind" && "${F[1]}" == */merged && "${F[2]}" == "$R1" &&
      "${F[3]}" == "--bind" && "${F[4]}" == */merged && "${F[5]}" == "$R2" ]]; then
    ok "binds each merged view over its own directory"
else
    fail "bind arguments: ${F[*]}"
fi

has_arg F "--bind" && ok "uses --bind (writable)" || fail "missing --bind"
grep -q "lowerdir=$R1" "$FUSE_LOG" && ok "uses the directory as lower layer" || fail "lowerdir missing"
grep -q "squash_to_uid=$(id -u)" "$FUSE_LOG" && ok "squashes to the caller uid" || fail "squash_to_uid missing"
grep -q "squash_to_gid=$(id -g)" "$FUSE_LOG" && ok "squashes to the caller gid" || fail "squash_to_gid missing"

TMP1="${F[1]%/merged}"
TMP2="${F[4]%/merged}"
[[ "$TMP1" == "${TMPDIR_TEST}"/* ]] && ok "tmpfs mode keeps the tree in a temporary directory" \
    || fail "unexpected throwaway tree: $TMP1"

PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
[[ ${#_BWRAP_FUSE_DIRS[@]} -eq 0 ]] && ok "cleanup resets the registry" || fail "registry not reset"
[[ ! -d "$TMP1" && ! -d "$TMP2" ]] && ok "cleanup removes throwaway directories" || fail "throwaway directories left"
grep -q -- "-u $TMP1/merged" "$UMOUNT_LOG" && ok "cleanup unmounts the view" || fail "unmount not recorded"

# Every disable marker falls back to the throwaway tree.
for _marker in tmpfs no none ""; do
    : > "$FUSE_LOG"
    MK=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw MK "${_marker}" "$D1"
    _mrc=$?
    [[ $_mrc -eq 0 && ${#MK[@]} -eq 3 ]] && ok "marker '${_marker:-<empty>}' uses the throwaway tree" \
        || fail "marker '${_marker:-<empty>}' returned $_mrc with ${#MK[@]} args"
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
done

: > "$FUSE_LOG"
G=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw G tmpfs "$D1" "$D1/"
[[ $(wc -l < "$FUSE_LOG") -eq 1 && ${#G[@]} -eq 3 ]] \
    && ok "deduplicates the same resolved directory" || fail "duplicate directory mounted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup

H=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs "relative/path" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a relative path" || fail "relative path accepted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs / 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "refuses to overlay /" || fail "overlay / accepted"
NOT_A_DIR=$(mktemp "${TMPDIR_TEST}/notadir.XXXXXX")
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs "$NOT_A_DIR" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a non-directory" || fail "non-directory accepted"
bwrap_fuse_rw 2>/dev/null
[[ $? -eq 2 ]] && ok "rejects a missing array name" || fail "missing array name accepted"

PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "relative/store" "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a relative store" || fail "relative store accepted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H / "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "refuses / as store" || fail "/ store accepted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$NOT_A_DIR" "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a non-directory store" || fail "non-directory store accepted"

bwrap_fuse_rw H 2>/dev/null
[[ $? -eq 2 ]] && ok "rejects a missing store" || fail "missing store accepted"
bwrap_fuse_rw H tmpfs 2>/dev/null
[[ $? -eq 2 ]] && ok "rejects a missing directory" || fail "missing directory accepted"

PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "/." "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "refuses /. as store" || fail "/. store accepted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "//" "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "refuses // as store" || fail "// store accepted"

BAD_DIR="${TMPDIR_TEST}/bad:name,dir"
mkdir -p "$BAD_DIR"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs "$BAD_DIR" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a directory with , or : in its name" || fail "unsafe directory accepted"

BAD_STORE="${TMPDIR_TEST}/bad,store"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$BAD_STORE" "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a store with , in its path" || fail "unsafe store accepted"

RESERVED_DIR="${TMPDIR_TEST}/nested/.bwrap/leaf"
mkdir -p "$RESERVED_DIR"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs "$RESERVED_DIR" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a directory with a reserved .bwrap component" \
    || fail "reserved .bwrap directory accepted"

RESERVED_STORE="${TMPDIR_TEST}/reserved/.bwrap"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$RESERVED_STORE" "$D1" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a store with a reserved .bwrap component" \
    || fail "reserved .bwrap store accepted"

NL_DIR="${TMPDIR_TEST}/nl"$'\n'"name"
mkdir -p "$NL_DIR"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H tmpfs "$NL_DIR" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a directory with a newline in its name" || fail "newline directory accepted"

OVL_PARENT=$(mktemp -d "${TMPDIR_TEST}/ovl.XXXXXX")
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$OVL_PARENT/child" "$OVL_PARENT" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a store inside the directory" || fail "store inside directory accepted"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$OVL_PARENT" "$OVL_PARENT" 2>/dev/null
[[ $? -eq 2 && ${#H[@]} -eq 0 ]] && ok "rejects a store equal to the directory" || fail "store equal to directory accepted"

# A symlinked .bwrap in the store is refused and its target left untouched.
SYMLINK_STORE=$(mktemp -d "${TMPDIR_TEST}/symstore.XXXXXX")
SYMLINK_TARGET=$(mktemp -d "${TMPDIR_TEST}/symtarget.XXXXXX")
: > "$SYMLINK_TARGET/keep"
mkdir -p "$SYMLINK_STORE$R1"
ln -s -- "$SYMLINK_TARGET" "$SYMLINK_STORE$R1/.bwrap"
SY=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw SY "$SYMLINK_STORE" "$D1" 2>"${TMPDIR_TEST}/fuse-symlink.err"
[[ $? -eq 1 && ${#SY[@]} -eq 0 ]] && ok "refuses a symlinked .bwrap in the store" \
    || fail "symlinked .bwrap accepted"
[[ -f "$SYMLINK_TARGET/keep" && ! -e "$SYMLINK_TARGET/upper" && ! -e "$SYMLINK_TARGET/work" ]] \
    && ok "leaves the symlink target untouched" || fail "symlink target was modified"
grep -q "refusing symlink in overlay tree" "${TMPDIR_TEST}/fuse-symlink.err" \
    && ok "reports the symlinked overlay component" || fail "missing symlink error"

# A symlinked upper/work/merged inside .bwrap is refused before it is used.
# The link target exists, so the old code mounted and returned 0.
for _comp in upper work merged; do
    SYMLINK_COMP=$(mktemp -d "${TMPDIR_TEST}/symcomp.XXXXXX")
    mkdir -p "$SYMLINK_COMP$R1/.bwrap" "$SYMLINK_TARGET/$_comp-target"
    ln -s -- "$SYMLINK_TARGET/$_comp-target" "$SYMLINK_COMP$R1/.bwrap/$_comp"
    SC=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw SC "$SYMLINK_COMP" "$D1" 2>/dev/null
    [[ $? -eq 1 && ${#SC[@]} -eq 0 ]] && ok "refuses a symlinked $_comp in .bwrap" \
        || fail "symlinked $_comp accepted"
done

# A symlinked lock is refused before ">" can truncate its target.
SYMLINK_LOCK=$(mktemp -d "${TMPDIR_TEST}/symlock.XXXXXX")
mkdir -p "$SYMLINK_LOCK$R1/.bwrap"
printf 'keep\n' > "$SYMLINK_TARGET/lock-target"
ln -s -- "$SYMLINK_TARGET/lock-target" "$SYMLINK_LOCK$R1/.bwrap/lock"
SL=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw SL "$SYMLINK_LOCK" "$D1" 2>/dev/null
[[ $? -eq 1 && ${#SL[@]} -eq 0 ]] && ok "refuses a symlinked lock in the store" \
    || fail "symlinked lock accepted"
[[ $(<"$SYMLINK_TARGET/lock-target") == keep ]] \
    && ok "does not truncate the lock symlink target" || fail "lock symlink target was truncated"

# A symlinked intermediate component of the store path is refused before
# mkdir -p can walk out through it.
SYMLINK_MID=$(mktemp -d "${TMPDIR_TEST}/symmid.XXXXXX")
SYMLINK_MID_TARGET=$(mktemp -d "${TMPDIR_TEST}/symmidtarget.XXXXXX")
SYMLINK_MID_COMP=${R1#/}
ln -s -- "$SYMLINK_MID_TARGET" "$SYMLINK_MID/${SYMLINK_MID_COMP%%/*}"
SM=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw SM "$SYMLINK_MID" "$D1" 2>/dev/null
[[ $? -eq 1 && ${#SM[@]} -eq 0 ]] && ok "refuses a symlinked component in the store path" \
    || fail "symlinked store path component accepted"
[[ -z "$(ls -A -- "$SYMLINK_MID_TARGET")" ]] \
    && ok "does not create the tree through the store symlink" \
    || fail "created a tree through the store symlink"

EMPTY_FUSE_PATH="${TMPDIR_TEST}/empty-fuse-path"
mkdir -p "$EMPTY_FUSE_PATH"
I=()
PATH="$EMPTY_FUSE_PATH" bwrap_fuse_rw I tmpfs "$D1" 2>/dev/null
[[ $? -eq 1 && ${#I[@]} -eq 0 ]] && ok "fails when fuse-overlayfs is missing" || fail "missing fuse-overlayfs accepted"

# Store mode: the tree lives under STORE and survives cleanup for reuse.
STORE=$(mktemp -d "${TMPDIR_TEST}/store.XXXXXX")
: > "$FUSE_LOG"
: > "$UMOUNT_LOG"
S=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw S "$STORE" "$D1"
[[ $? -eq 0 && ${#S[@]} -eq 3 ]] && ok "store mode mounts one view" || fail "store mode failed"
grep -q "lowerdir=$R1" "$FUSE_LOG" && ok "store view uses the directory as lower layer" || fail "store lowerdir missing"
grep -q "upperdir=$STORE$R1/.bwrap/upper" "$FUSE_LOG" \
    && ok "store keeps the upper layer under the mirrored path" || fail "store upperdir missing"
[[ -d "$STORE$R1/.bwrap/upper" && -d "$STORE$R1/.bwrap/work" && -d "$STORE$R1/.bwrap/merged" ]] \
    && ok "store holds the overlay tree" || fail "overlay tree missing"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
[[ ${#_BWRAP_FUSE_DIRS[@]} -eq 0 ]] && ok "store cleanup resets the registry" || fail "registry not reset"
[[ -d "$STORE$R1" ]] && ok "store keeps its tree for reuse" || fail "store tree removed"

: > "$FUSE_LOG"
S2=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw S2 "$STORE" "$D1" "$D2"
[[ $? -eq 0 && ${#S2[@]} -eq 6 ]] && ok "one store serves several directories" || fail "store multi-dir failed"
[[ -d "$STORE$R1/.bwrap/upper" && -d "$STORE$R2/.bwrap/upper" ]] \
    && ok "each directory gets its own store subtree" || fail "per-directory store subtree missing"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup

# Ancestors bind before descendants so an outer overlay cannot hide an inner one.
NEST=$(mktemp -d "${TMPDIR_TEST}/nest.XXXXXX")
mkdir -p "$NEST/sub/deep"
: > "$FUSE_LOG"
N=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw N tmpfs "$NEST/sub/deep" "$NEST" "$NEST/sub"
NRES=$?
[[ $NRES -eq 0 && ${#N[@]} -eq 9 && "${N[2]}" == "$NEST" &&
   "${N[5]}" == "$NEST/sub" && "${N[8]}" == "$NEST/sub/deep" ]] \
    && ok "binds ancestors before descendants" || fail "nested bind order: rc=$NRES args=${N[*]}"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup

# Callers such as ci_cont run under set -e; bwrap_fuse_rw must not abort them.
# Run the subshell standalone: under "if ( ... )" bash ignores set -e inside.
(
    set -euo pipefail
    SE=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw SE tmpfs "$D1" "$D2"
    [[ ${#SE[@]} -eq 6 ]]
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
)
SET_E_RC=$?
if [[ $SET_E_RC -eq 0 ]]; then
    ok "does not abort a set -e caller with several directories"
else
    fail "set -e aborted bwrap_fuse_rw (rc=$SET_E_RC)"
fi

# The library is documented to be loaded from a helper function (_src pattern).
# Load it that way in a fresh shell: a plain "declare -A" registry would be
# function-local and cleanup would abort on the path subscript.
# _tests_root comes from test-base.sh; fall back to $PWD if run out of order.
SRC_FN_ERR="${TMPDIR_TEST}/fuse-src-fn.err"
SRC_FN_RC=0
bash -c '
    set -euo pipefail
    _src() { local p; p=$1 && . "$p" || exit 1; }
    _src "$1/bwrap-common.sh"
    export PATH="$2:$PATH" FAKE_FUSE_LOG="$3" FAKE_UMOUNT_LOG="$4"
    SF=()
    bwrap_fuse_rw SF tmpfs "$5"
    _bwrap_fuse_cleanup
' _ "${_tests_root:-$PWD}" "$FUSE_FAKEBIN" "$FUSE_LOG" "$UMOUNT_LOG" "$D1" \
    >/dev/null 2>"$SRC_FN_ERR" || SRC_FN_RC=$?
if [[ $SRC_FN_RC -eq 0 ]]; then
    ok "works when sourced from a helper function"
else
    fail "sourcing from a helper function breaks the overlay registry (rc=$SRC_FN_RC, stderr=$(cat "$SRC_FN_ERR" 2>/dev/null))"
fi

# An overlay tree is locked so two runs cannot share one upper layer.
if command -v flock >/dev/null 2>&1; then
    LOCKSTORE=$(mktemp -d "${TMPDIR_TEST}/lock.XXXXXX")
    L1=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw L1 "$LOCKSTORE" "$D1"
    [[ $? -eq 0 && ${#L1[@]} -eq 3 ]] && ok "acquires the overlay tree lock" || fail "tree lock not acquired"
    L2=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw L2 "$LOCKSTORE" "$D1" 2>/dev/null
    [[ $? -eq 1 && ${#L2[@]} -eq 0 ]] && ok "refuses a tree held by another run" || fail "busy tree accepted"
    L4=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw L4 "$LOCKSTORE" "$D2"
    [[ $? -eq 0 && ${#L4[@]} -eq 3 ]] && ok "one store serves disjoint trees concurrently" \
        || fail "shared store rejected other directory"
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
    L3=()
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw L3 "$LOCKSTORE" "$D1"
    [[ $? -eq 0 && ${#L3[@]} -eq 3 ]] && ok "releases the tree lock on cleanup" || fail "tree lock not released"
    PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
else
    skip "overlay tree lock (flock not available)"
fi

# An unopenable lock file is an error, not a silent pass.
LOCK_BLOCKED=$(mktemp -d "${TMPDIR_TEST}/lockblock.XXXXXX")
mkdir -p "$LOCK_BLOCKED$R1/.bwrap/lock"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw H "$LOCK_BLOCKED" "$D1" 2>/dev/null
[[ $? -eq 1 && ${#H[@]} -eq 0 ]] && ok "fails when the tree lock cannot be opened" \
    || fail "unopenable tree lock ignored"

# No flock in PATH: a store cannot be locked, so the run is refused.
if command -v flock >/dev/null 2>&1; then
    FUSE_MINBIN="${TMPDIR_TEST}/minbin"
    mkdir -p "$FUSE_MINBIN"
    for _tool in realpath id mkdir mktemp rm bash; do
        ln -sf "$(command -v "$_tool")" "$FUSE_MINBIN/$_tool"
    done
    for _tool in fuse-overlayfs fusermount3 mountpoint; do
        ln -sf "${FUSE_FAKEBIN}/$_tool" "$FUSE_MINBIN/$_tool"
    done
    NOLOCK_STORE=$(mktemp -d "${TMPDIR_TEST}/nolock.XXXXXX")
    NL=()
    PATH="$FUSE_MINBIN" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
        bwrap_fuse_rw NL "$NOLOCK_STORE" "$D1" 2>"${TMPDIR_TEST}/fuse-noflock.err"
    [[ $? -eq 1 && ${#NL[@]} -eq 0 ]] && ok "refuses a store without flock" || fail "unlocked store accepted"
    grep -q "refusing unlocked store" "${TMPDIR_TEST}/fuse-noflock.err" \
        && ok "reports the missing flock" || fail "missing no-flock error"
    PATH="$FUSE_MINBIN" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
else
    skip "store without flock (flock not available)"
fi

FAKE_BWRAP_BIN="${TMPDIR_TEST}/fuse-fake-bwrap"
mkdir -p "$FAKE_BWRAP_BIN"
cat > "${FAKE_BWRAP_BIN}/bwrap" << 'EOF'
#!/usr/bin/env bash
exit "${FAKE_BWRAP_RC:-5}"
EOF
chmod +x "${FAKE_BWRAP_BIN}/bwrap"

: > "$UMOUNT_LOG"
(
    trap - EXIT
    export PATH="${FUSE_FAKEBIN}:${FAKE_BWRAP_BIN}:${PATH}"
    export FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" FAKE_BWRAP_RC=5
    _BWRAP_DBUS_PROXY_PIDS=()
    _BWRAP_DBUS_PROXY_SOCKETS=()
    _BWRAP_ARGS_FDS=()
    _BWRAP_SECCOMP_REFRESH_FDS=()
    _BWRAP_EXEC_BUNDLED=0
    _BWRAP_FUSE_DIRS=()
    _BWRAP_FUSE_KEEP=()
    J=()
    bwrap_fuse_rw J tmpfs "$D1" || exit $?
    bwrap_exec "${J[@]}" -- /bin/true
)
EXEC_RC=$?
[[ $EXEC_RC -eq 5 ]] && ok "bwrap_exec preserves the child status with overlays" || fail "bwrap_exec returned $EXEC_RC"
UMOUNTED_MERGED=$(tail -n 1 "$UMOUNT_LOG" | awk '{print $2}')
[[ -n "$UMOUNTED_MERGED" && ! -d "${UMOUNTED_MERGED%/merged}" ]] \
    && ok "bwrap_exec cleanup removes the overlay" || fail "overlay not cleaned after bwrap_exec"

# The store lock is held by the caller only; bwrap and the sandbox must not see it.
if command -v flock >/dev/null 2>&1; then
    FD_LOG="${TMPDIR_TEST}/fuse-fd-inherit.log"
    FD_BWRAP_BIN="${TMPDIR_TEST}/fuse-fd-bwrap"
    mkdir -p "$FD_BWRAP_BIN"
    cat > "${FD_BWRAP_BIN}/bwrap" << 'EOF'
#!/usr/bin/env bash
for _f in /proc/self/fd/*; do
    readlink "$_f" 2>/dev/null
done > "${FAKE_FD_LOG:?}"
exit 0
EOF
    chmod +x "${FD_BWRAP_BIN}/bwrap"
    INH_STORE=$(mktemp -d "${TMPDIR_TEST}/inherit.XXXXXX")
    (
        trap - EXIT
        export PATH="${FUSE_FAKEBIN}:${FD_BWRAP_BIN}:${PATH}"
        export FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" FAKE_FD_LOG="$FD_LOG"
        _BWRAP_FUSE_DIRS=(); _BWRAP_FUSE_KEEP=(); _BWRAP_FUSE_LOCKS=()
        _BWRAP_DBUS_PROXY_PIDS=(); _BWRAP_DBUS_PROXY_SOCKETS=()
        _BWRAP_ARGS_FDS=(); _BWRAP_SECCOMP_REFRESH_FDS=(); _BWRAP_EXEC_BUNDLED=0
        I2=()
        bwrap_fuse_rw I2 "$INH_STORE" "$D1" || exit $?
        bwrap_exec "${I2[@]}" -- /bin/true
    )
    grep -qF -- "$INH_STORE$R1/.bwrap/lock" "$FD_LOG" \
        && fail "tree lock fd leaked into bwrap" || ok "tree lock fd is not inherited by bwrap"
else
    skip "lock fd inheritance (flock not available)"
fi

: > "$UMOUNT_LOG"
M=$(mktemp -d "${TMPDIR_TEST}/rw3.XXXXXX")
K=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw K tmpfs "$M"
KTMP="${K[1]%/merged}"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" FAKE_UMOUNT_RC=1 FAKE_UMOUNT_LAZY_RC=1 \
    FAKE_MOUNTPOINT_RC=0 \
    _bwrap_fuse_cleanup 2>"${TMPDIR_TEST}/fuse-still-mounted.err"
grep -q "overlay still mounted" "${TMPDIR_TEST}/fuse-still-mounted.err" \
    && ok "warns when the overlay could not be unmounted" || fail "missing still-mounted warning"
[[ -d "$KTMP" ]] && ok "keeps the tree when still mounted" || fail "removed a live mount tree"
rm -rf -- "$KTMP"
_BWRAP_FUSE_DIRS=()
_BWRAP_FUSE_KEEP=()
_BWRAP_FUSE_LOCKS=()

# A successful lazy unmount warns because the FUSE daemon may still hold the mount.
: > "$UMOUNT_LOG"
LM=$(mktemp -d "${TMPDIR_TEST}/rw4.XXXXXX")
LZ=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw LZ tmpfs "$LM"
LZTMP="${LZ[1]%/merged}"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" FAKE_UMOUNT_RC=1 FAKE_UMOUNT_LAZY_RC=0 \
    _bwrap_fuse_cleanup 2>"${TMPDIR_TEST}/fuse-lazy.err"
grep -q "lazy-unmounted" "${TMPDIR_TEST}/fuse-lazy.err" \
    && ok "warns when the overlay is only lazily unmounted" || fail "missing lazy-unmount warning"
[[ ! -d "$LZTMP" ]] && ok "removes the tree after a lazy unmount" || fail "tree left after lazy unmount"
_BWRAP_FUSE_DIRS=()
_BWRAP_FUSE_KEEP=()
_BWRAP_FUSE_LOCKS=()

# Real fuse-overlayfs when the kernel exposes /dev/fuse.
if command -v fuse-overlayfs >/dev/null 2>&1 && [[ -e /dev/fuse ]]; then
    INT_DIR=$(mktemp -d "${TMPDIR_TEST}/int-lower.XXXXXX")
    INT_STORE=$(mktemp -d "${TMPDIR_TEST}/int-store.XXXXXX")
    INT=()
    if bwrap_fuse_rw INT "$INT_STORE" "$INT_DIR"; then
        INT_MERGED="${_BWRAP_FUSE_DIRS[0]}/.bwrap/merged"
        if printf 'new\n' > "$INT_MERGED/probe" 2>/dev/null; then
            ok "real fuse-overlayfs view is writable"
        else
            fail "real fuse-overlayfs view is not writable"
        fi
        if [[ -e "$INT_DIR/probe" ]]; then
            fail "real fuse-overlayfs write leaked to the lower layer"
        else
            ok "real fuse-overlayfs keeps the lower layer untouched"
        fi
        _bwrap_fuse_cleanup
    else
        fail "real fuse-overlayfs: bwrap_fuse_rw failed"
    fi
else
    skip "real fuse-overlayfs integration (requires fuse-overlayfs and /dev/fuse)"
fi
