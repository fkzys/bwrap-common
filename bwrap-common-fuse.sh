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
declare -gA _BWRAP_FUSE_KEEP=()

# Reject paths fuse-overlayfs would split the -o string on.
_bwrap_fuse_path_safe() {
    [[ $1 != *[,:\\]* && $1 != *$'\n'* ]]
}

# True when a path has a reserved ".bwrap" component (overlay internals).
_bwrap_fuse_reserved() {
    [[ $1 == */.bwrap || $1 == */.bwrap/* ]]
}

# Close the tree-lock descriptors.  Called in a subshell before spawning the
# FUSE daemon so it does not inherit (and hold) the lock.
_bwrap_fuse_close_locks() {
    local _lfd
    for _lfd in "${_BWRAP_FUSE_LOCKS[@]}"; do
        exec {_lfd}>&- 2>/dev/null || true
    done
}

# Lock one overlay tree so a second run cannot share its upper layer.
_bwrap_fuse_lock() {
    if ! command -v flock >/dev/null 2>&1; then
        echo "bwrap_fuse_rw: flock not found; refusing unlocked store: $1" >&2
        return 1
    fi
    local _lockfd
    # Opening ">" truncates, so a symlinked lock would clobber its target.
    if [[ -L $1/lock ]]; then
        echo "bwrap_fuse_rw: refusing symlink in overlay tree: $1/lock" >&2
        return 1
    fi
    if ! exec {_lockfd}>"$1/lock" 2>/dev/null; then
        echo "bwrap_fuse_rw: cannot open lock: $1/lock" >&2
        return 1
    fi
    if flock -n "$_lockfd" 2>/dev/null; then
        _BWRAP_FUSE_LOCKS+=("$_lockfd")
        return 0
    fi
    exec {_lockfd}>&- 2>/dev/null || true
    echo "bwrap_fuse_rw: overlay tree in use by another run: $1" >&2
    return 1
}

# Unmount every overlay; store trees survive for reuse.
_bwrap_fuse_cleanup() {
    local _tmp _merged _fusermount _unmounted _lazy
    _fusermount=fusermount3
    command -v "$_fusermount" >/dev/null 2>&1 || _fusermount=fusermount
    for _tmp in "${_BWRAP_FUSE_DIRS[@]}"; do
        _merged="$_tmp/.bwrap/merged"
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
    # Release the tree locks held by this run.
    _bwrap_fuse_close_locks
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
        if _bwrap_fuse_reserved "$_store"; then
            echo "bwrap_fuse_rw: store path contains a reserved .bwrap component: $_store" >&2
            return 2
        fi
        if ! mkdir -p -- "$_store"; then
            echo "bwrap_fuse_rw: cannot create store: $_store" >&2
            return 1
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
        if _bwrap_fuse_reserved "$_resolved"; then
            echo "bwrap_fuse_rw: path contains a reserved .bwrap component: $_resolved" >&2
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

    # Order by nesting depth so an outer overlay never hides an inner one.
    if (( ${#_dirs[@]} > 1 )); then
        local _slashes _at
        local -a _sorted=() _depth=()
        for _resolved in "${_dirs[@]}"; do
            _slashes=${_resolved//[!\/]/}
            _at=0
            while (( _at < ${#_sorted[@]} )) && (( ${#_depth[_at]} <= ${#_slashes} )); do
                _at=$((_at + 1))
            done
            _sorted=("${_sorted[@]:0:_at}" "$_resolved" "${_sorted[@]:_at}")
            _depth=("${_depth[@]:0:_at}" "$_slashes" "${_depth[@]:_at}")
        done
        _dirs=("${_sorted[@]}")
    fi

    local _uid _gid _tmp _meta _fusermount _part _probe _link
    _uid=$(id -u)
    _gid=$(id -g)
    _fusermount=fusermount3
    command -v "$_fusermount" >/dev/null 2>&1 || _fusermount=fusermount
    for _resolved in "${_dirs[@]}"; do
        if (( _use_store )); then
            # One subtree per DIR so a shared store stays reusable.
            _tmp="${_store}${_resolved}"
        elif ! _tmp=$(mktemp -d); then
            echo "bwrap_fuse_rw: cannot create overlay directory" >&2
            return 1
        fi
        # Overlay internals live under a reserved ".bwrap" dir so a normal
        # directory named upper/work/merged cannot collide with them.
        _meta="$_tmp/.bwrap"
        # mkdir -p must not walk out of the store through a symlinked
        # component (e.g. STORE/usr -> /elsewhere): probe the deepest existing
        # prefix of the tree path before creating anything.
        if (( _use_store )); then
            _probe=$_tmp
            while [[ $_probe != / && ! -e $_probe && ! -L $_probe ]]; do
                _probe=${_probe%/*}
            done
            if [[ $_probe != "$(realpath -e -- "$_probe" 2>/dev/null)" ]]; then
                # Name the symlinked component rather than the path that
                # resolved through it (canonical store path => it is a link).
                _link=$_probe
                while [[ $_link != / && ! -L $_link ]]; do
                    _link=${_link%/*}
                done
                [[ $_link == / ]] && _link=$_probe
                echo "bwrap_fuse_rw: refusing symlink in overlay tree: $_link" >&2
                return 1
            fi
        fi
        if ! mkdir -p -- "$_tmp" "$_meta"; then
            echo "bwrap_fuse_rw: cannot create overlay tree: $_tmp" >&2
            return 1
        fi
        # A symlinked component would let rm -rf and mkdir follow the link out
        # of the tree, so refuse it before touching anything.
        if [[ -L $_meta ]]; then
            echo "bwrap_fuse_rw: refusing symlink in overlay tree: $_meta" >&2
            return 1
        fi
        for _part in upper work merged; do
            if [[ -L $_meta/$_part ]]; then
                echo "bwrap_fuse_rw: refusing symlink in overlay tree: $_meta/$_part" >&2
                return 1
            fi
        done
        if (( _use_store )); then
            _bwrap_fuse_lock "$_meta" || return 1
            # Clear a mount left on merged by an aborted run, only if mounted.
            if ! command -v mountpoint >/dev/null 2>&1 ||
               mountpoint -q -- "$_meta/merged" 2>/dev/null; then
                "$_fusermount" -uz "$_meta/merged" 2>/dev/null || true
            fi
        fi
        _BWRAP_FUSE_DIRS+=("$_tmp")
        if (( _use_store )); then
            _BWRAP_FUSE_KEEP[$_tmp]=1
        fi

        # Overlayfs needs an empty workdir; keep upper for reuse.
        rm -rf -- "$_meta/work" 2>/dev/null || true
        if ! mkdir -p -- "$_meta/upper" "$_meta/work" "$_meta/merged"; then
            echo "bwrap_fuse_rw: cannot prepare overlay for: $_resolved" >&2
            return 1
        fi
        # Close the tree lock in this subshell so the FUSE daemon cannot
        # inherit and hold it.
        if ! (
            _bwrap_fuse_close_locks
            fuse-overlayfs \
                -o "lowerdir=$_resolved,upperdir=$_meta/upper,workdir=$_meta/work,squash_to_uid=$_uid,squash_to_gid=$_gid" \
                "$_meta/merged"
        ); then
            echo "bwrap_fuse_rw: fuse-overlayfs failed for: $_resolved" >&2
            return 1
        fi

        _bwrap_fuse_arr+=(--bind "$_meta/merged" "$_resolved")
    done
    return 0
}
