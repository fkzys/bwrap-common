#!/usr/bin/env bash
# bwrap-common: writable FUSE overlay internals.
# Loaded by bwrap-common.sh; do not source directly.
#
# Copyright (C) 2026 fkzys <fkzys@proton.me>
#                    https://github.com/fkzys/bwrap-common
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

_BWRAP_FUSE_DIRS=()
declare -A _BWRAP_FUSE_KEEP=()

# Unmount every overlay; store trees survive for reuse.
_bwrap_fuse_cleanup() {
    local _tmp _merged _fusermount _unmounted
    for _tmp in "${_BWRAP_FUSE_DIRS[@]}"; do
        _merged="$_tmp/merged"
        _fusermount=fusermount3
        command -v "$_fusermount" >/dev/null 2>&1 || _fusermount=fusermount

        _unmounted=0
        if "$_fusermount" -u "$_merged" 2>/dev/null; then
            _unmounted=1
        elif "$_fusermount" -uz "$_merged" 2>/dev/null; then
            _unmounted=1
        fi

        if (( _unmounted )); then
            if [[ -z ${_BWRAP_FUSE_KEEP[$_tmp]:-} ]]; then
                rm -rf -- "$_tmp" 2>/dev/null || true
            fi
        elif ! command -v mountpoint >/dev/null 2>&1; then
            _bwrap_warn "bwrap_fuse_rw: cannot verify unmount at $_merged; leaving $_tmp"
        elif mountpoint -q -- "$_merged" 2>/dev/null; then
            _bwrap_warn "bwrap_fuse_rw: overlay still mounted at $_merged"
        elif [[ -z ${_BWRAP_FUSE_KEEP[$_tmp]:-} ]]; then
            rm -rf -- "$_tmp" 2>/dev/null || true
        fi
    done
    _BWRAP_FUSE_DIRS=()
    _BWRAP_FUSE_KEEP=()
}

# bwrap_fuse_rw ARRAYNAME STORE DIR [DIR...]
# Writable fuse-overlayfs view per DIR; STORE keeps the tree between runs,
# "tmpfs"/"no"/"none" uses a throwaway tree.
bwrap_fuse_rw() {
    if (( $# < 1 )); then
        echo "bwrap_fuse_rw: missing array name" >&2
        return 2
    fi
    local -n _bwrap_fuse_arr=$1
    shift
    (( $# )) || return 0

    local _store=$1
    shift
    (( $# )) || return 0

    if ! command -v fuse-overlayfs >/dev/null 2>&1; then
        echo "bwrap_fuse_rw: fuse-overlayfs not found" >&2
        return 1
    fi
    if ! command -v fusermount3 >/dev/null 2>&1 &&
       ! command -v fusermount >/dev/null 2>&1; then
        echo "bwrap_fuse_rw: fusermount3/fusermount not found" >&2
        return 1
    fi

    local _use_store=1
    case $_store in
        ''|no|none|tmpfs) _use_store=0 ;;
    esac

    if (( _use_store )); then
        if [[ $_store != /* ]]; then
            echo "bwrap_fuse_rw: store is not an absolute path: $_store" >&2
            return 2
        fi
        if [[ $_store == / ]]; then
            echo "bwrap_fuse_rw: refusing / as store" >&2
            return 2
        fi
        if [[ -e $_store && ! -d $_store ]]; then
            echo "bwrap_fuse_rw: store is not a directory: $_store" >&2
            return 2
        fi
        if ! _store=$(realpath -m -- "$_store"); then
            echo "bwrap_fuse_rw: cannot resolve store: $_store" >&2
            return 2
        fi
        if ! mkdir -p -- "$_store"; then
            echo "bwrap_fuse_rw: cannot create store: $_store" >&2
            return 1
        fi
        _store=${_store%/}
    fi

    local _dir _resolved
    local -a _dirs=()
    local -A _seen=()
    for _dir in "$@"; do
        if [[ $_dir != /* ]]; then
            echo "bwrap_fuse_rw: not an absolute path: $_dir" >&2
            return 2
        fi
        if [[ $_dir == / ]]; then
            echo "bwrap_fuse_rw: refusing to overlay /" >&2
            return 2
        fi
        if [[ ! -d $_dir ]]; then
            echo "bwrap_fuse_rw: not a directory: $_dir" >&2
            return 2
        fi
        if ! _resolved=$(realpath -e -- "$_dir"); then
            echo "bwrap_fuse_rw: cannot resolve: $_dir" >&2
            return 2
        fi
        [[ -n ${_seen[$_resolved]:-} ]] && continue
        _seen[$_resolved]=1
        _dirs+=("$_resolved")
    done

    local _uid _gid _tmp
    _uid=$(id -u)
    _gid=$(id -g)
    for _resolved in "${_dirs[@]}"; do
        if (( _use_store )); then
            # One subtree per DIR so a shared store stays reusable.
            _tmp="${_store}${_resolved}"
        elif ! _tmp=$(mktemp -d); then
            echo "bwrap_fuse_rw: cannot create overlay directory" >&2
            return 1
        fi
        _BWRAP_FUSE_DIRS+=("$_tmp")
        if (( _use_store )); then
            _BWRAP_FUSE_KEEP[$_tmp]=1
        fi
        _bwrap_install_cleanup

        # Overlayfs needs an empty workdir; keep upper for reuse.
        rm -rf -- "$_tmp/work" 2>/dev/null || true
        if ! mkdir -p -- "$_tmp/upper" "$_tmp/work" "$_tmp/merged"; then
            echo "bwrap_fuse_rw: cannot prepare overlay for: $_resolved" >&2
            return 1
        fi
        if ! fuse-overlayfs \
            -o "lowerdir=$_resolved,upperdir=$_tmp/upper,workdir=$_tmp/work,squash_to_uid=$_uid,squash_to_gid=$_gid" \
            "$_tmp/merged"; then
            echo "bwrap_fuse_rw: fuse-overlayfs failed for: $_resolved" >&2
            return 1
        fi

        _bwrap_fuse_arr+=(--bind "$_tmp/merged" "$_resolved")
    done
    return 0
}
