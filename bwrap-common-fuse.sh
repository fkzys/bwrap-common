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
_BWRAP_FUSE_LOCKS=()
declare -A _BWRAP_FUSE_KEEP=()

# Reject paths fuse-overlayfs would split the -o string on.
_bwrap_fuse_path_safe() {
    [[ $1 != *[,:\\]* && $1 != *$'\n'* ]]
}

# Unmount every overlay; store trees survive for reuse.
_bwrap_fuse_cleanup() {
    local _tmp _merged _fusermount _unmounted _lazy _lfd
    _fusermount=fusermount3
    command -v "$_fusermount" >/dev/null 2>&1 || _fusermount=fusermount
    for _tmp in "${_BWRAP_FUSE_DIRS[@]}"; do
        _merged="$_tmp/merged"
        _unmounted=0
        _lazy=0
        if "$_fusermount" -u "$_merged" 2>/dev/null; then
            _unmounted=1
        elif "$_fusermount" -uz "$_merged" 2>/dev/null; then
            _unmounted=1
            _lazy=1
        fi

        if (( _unmounted )); then
            if (( _lazy )); then
                _bwrap_warn "bwrap_fuse_rw: lazy-unmounted $_merged; the FUSE daemon may still hold it"
            fi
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
    # Release the store locks held by this run.
    for _lfd in "${_BWRAP_FUSE_LOCKS[@]}"; do
        eval "exec ${_lfd}>&-" 2>/dev/null || true
    done
    _BWRAP_FUSE_DIRS=()
    _BWRAP_FUSE_KEEP=()
    _BWRAP_FUSE_LOCKS=()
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
    if (( ! $# )); then
        echo "bwrap_fuse_rw: missing store" >&2
        return 2
    fi
    local _store=$1
    shift
    if (( ! $# )); then
        echo "bwrap_fuse_rw: missing directory" >&2
        return 2
    fi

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
        if [[ -e $_store && ! -d $_store ]]; then
            echo "bwrap_fuse_rw: store is not a directory: $_store" >&2
            return 2
        fi
        if ! _store=$(realpath -m -- "$_store"); then
            echo "bwrap_fuse_rw: cannot resolve store: $_store" >&2
            return 2
        fi
        _store=${_store%/}
        # Catch / and /. and // once realpath has collapsed them.
        if [[ -z $_store ]]; then
            echo "bwrap_fuse_rw: refusing / as store" >&2
            return 2
        fi
        if ! _bwrap_fuse_path_safe "$_store"; then
            echo "bwrap_fuse_rw: store path contains a character fuse-overlayfs splits on: $_store" >&2
            return 2
        fi
        if ! mkdir -p -- "$_store"; then
            echo "bwrap_fuse_rw: cannot create store: $_store" >&2
            return 1
        fi
        # One flock per store so concurrent runs cannot share one upper layer.
        if command -v flock >/dev/null 2>&1; then
            local _lockfd
            if exec {_lockfd}>"$_store/.lock"; then
                if flock -n "$_lockfd" 2>/dev/null; then
                    _BWRAP_FUSE_LOCKS+=("$_lockfd")
                else
                    exec {_lockfd}>&- 2>/dev/null || true
                    echo "bwrap_fuse_rw: store is in use by another run: $_store" >&2
                    return 1
                fi
            fi
        fi
    fi

    _bwrap_install_cleanup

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
        if ! _bwrap_fuse_path_safe "$_resolved"; then
            echo "bwrap_fuse_rw: path contains a character fuse-overlayfs splits on: $_resolved" >&2
            return 2
        fi
        [[ -n ${_seen[$_resolved]:-} ]] && continue
        _seen[$_resolved]=1
        _dirs+=("$_resolved")
    done

    if (( _use_store )); then
        for _resolved in "${_dirs[@]}"; do
            if [[ $_store == "$_resolved" || $_store == "$_resolved"/* ]]; then
                echo "bwrap_fuse_rw: store $_store is inside overlay directory $_resolved" >&2
                return 2
            fi
        done
    fi

    # Ancestors first so an outer overlay does not hide an inner one.
    if (( ${#_dirs[@]} > 1 )); then
        local _ins _at
        local -a _sorted=()
        for _resolved in "${_dirs[@]}"; do
            _at=0
            while (( _at < ${#_sorted[@]} )) && (( ${#_sorted[_at]} <= ${#_resolved} )); do
                (( _at++ ))
            done
            _sorted=("${_sorted[@]:0:_at}" "$_resolved" "${_sorted[@]:_at}")
        done
        _dirs=("${_sorted[@]}")
    fi

    local _uid _gid _tmp _fusermount
    _uid=$(id -u)
    _gid=$(id -g)
    _fusermount=fusermount3
    command -v "$_fusermount" >/dev/null 2>&1 || _fusermount=fusermount
    for _resolved in "${_dirs[@]}"; do
        if (( _use_store )); then
            # One subtree per DIR so a shared store stays reusable.
            _tmp="${_store}${_resolved}"
            # Clear a mount left on merged by an aborted run.
            "$_fusermount" -uz "$_tmp/merged" 2>/dev/null || true
        elif ! _tmp=$(mktemp -d); then
            echo "bwrap_fuse_rw: cannot create overlay directory" >&2
            return 1
        fi
        _BWRAP_FUSE_DIRS+=("$_tmp")
        if (( _use_store )); then
            _BWRAP_FUSE_KEEP[$_tmp]=1
        fi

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
