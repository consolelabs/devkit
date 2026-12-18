# scratch-repo.sh -- sourced helper: is a repo a throwaway fixture whose pushes cannot leave the temp directory?
# shellcheck shell=bash
#
# scratch_push <root> <remote>: 0 when <root> and every push URL of <remote> sit under a temp directory. Both
# are needed: a clone in /tmp whose origin is a real checkout pushes to that checkout. A network URL, a
# missing remote or a path that does not exist is never scratch.
#
# KIT_SCRATCH_ROOTS: colon-separated temp directories. Set to the empty string it turns the exemption off (the
# gate's own tests run in a temp directory and need the real answer).

_scratch_path() {   # _scratch_path <dir>: 0 when the physical directory is strictly inside a scratch root
  local d r; d="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
  local -a roots
  IFS=: read -ra roots <<< "${KIT_SCRATCH_ROOTS-/tmp:/var/folders:${TMPDIR:-/tmp}}"
  for r in ${roots[@]+"${roots[@]}"}; do
    r="$(cd "${r:-/nonexistent}" 2>/dev/null && pwd -P)" || continue
    [ "$r" != / ] || continue
    case "$d" in "$r"/*) return 0 ;; esac
  done
  return 1
}

scratch_push() {
  local urls u
  _scratch_path "$1" || return 1
  urls="$(git -C "$1" remote get-url --push --all "$2" 2>/dev/null)" && [ -n "$urls" ] || return 1
  while IFS= read -r u; do
    u="${u#file://}"
    case "$u" in /*) ;; *) return 1 ;; esac
    _scratch_path "$u" || return 1
  done <<< "$urls"
}
