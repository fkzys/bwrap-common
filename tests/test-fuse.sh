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
exit "${FAKE_UMOUNT_RC:-0}"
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
grep -q "upperdir=$STORE$R1/upper" "$FUSE_LOG" \
    && ok "store keeps the upper layer under the mirrored path" || fail "store upperdir missing"
[[ -d "$STORE$R1/upper" && -d "$STORE$R1/work" && -d "$STORE$R1/merged" ]] \
    && ok "store holds the overlay tree" || fail "overlay tree missing"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup
[[ ${#_BWRAP_FUSE_DIRS[@]} -eq 0 ]] && ok "store cleanup resets the registry" || fail "registry not reset"
[[ -d "$STORE$R1" ]] && ok "store keeps its tree for reuse" || fail "store tree removed"

: > "$FUSE_LOG"
S2=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw S2 "$STORE" "$D1" "$D2"
[[ $? -eq 0 && ${#S2[@]} -eq 6 ]] && ok "one store serves several directories" || fail "store multi-dir failed"
[[ -d "$STORE$R1/upper" && -d "$STORE$R2/upper" ]] \
    && ok "each directory gets its own store subtree" || fail "per-directory store subtree missing"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" _bwrap_fuse_cleanup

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

: > "$UMOUNT_LOG"
M=$(mktemp -d "${TMPDIR_TEST}/rw3.XXXXXX")
K=()
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_FUSE_LOG="$FUSE_LOG" FAKE_UMOUNT_LOG="$UMOUNT_LOG" \
    bwrap_fuse_rw K tmpfs "$M"
KTMP="${K[1]%/merged}"
PATH="${FUSE_FAKEBIN}:${PATH}" FAKE_UMOUNT_LOG="$UMOUNT_LOG" FAKE_UMOUNT_RC=1 FAKE_MOUNTPOINT_RC=0 \
    _bwrap_fuse_cleanup 2>"${TMPDIR_TEST}/fuse-still-mounted.err"
grep -q "overlay still mounted" "${TMPDIR_TEST}/fuse-still-mounted.err" \
    && ok "warns when the overlay could not be unmounted" || fail "missing still-mounted warning"
[[ -d "$KTMP" ]] && ok "keeps the tree when still mounted" || fail "removed a live mount tree"
rm -rf -- "$KTMP"
_BWRAP_FUSE_DIRS=()
_BWRAP_FUSE_KEEP=()
