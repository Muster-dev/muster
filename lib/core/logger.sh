#!/usr/bin/env bash
# muster/lib/core/logger.sh — Logging functions
# Respects MUSTER_QUIET (suppress info) and MUSTER_VERBOSE (enable debug)
#
# One symbol set for every command:  ✓ ok   ✗ error   ! warning   › info/step
# • list item   → next.  ASCII fallback (* x ! > -) when the locale isn't
# UTF-8 or MUSTER_ASCII=1.

# shellcheck disable=SC2034
_muster_utf8() {
  [[ "${MUSTER_ASCII:-}" == "1" || "${MUSTER_ASCII:-}" == "true" ]] && return 1
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  # No locale at all (minimal containers, CI): the rest of muster already
  # prints UTF-8, so keep it; an explicit non-UTF-8 locale gets ASCII.
  [[ -z "$loc" ]] && return 0
  case "$loc" in
    *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) return 0 ;;
  esac
  return 1
}

if _muster_utf8; then
  SYM_OK='✓' SYM_ERR='✗' SYM_WARN='!' SYM_INFO='›' SYM_BULLET='•' SYM_ARROW='→' SYM_DEBUG='·'
else
  SYM_OK='*' SYM_ERR='x' SYM_WARN='!' SYM_INFO='>' SYM_BULLET='-' SYM_ARROW='->' SYM_DEBUG='.'
fi

log()   { [[ "$MUSTER_QUIET" == "true" ]] && return; printf '  %b%s%b %s\n' "$GREEN" "$SYM_INFO" "$RESET" "$1"; }
warn()  { printf '  %b%s%b %s\n' "$YELLOW" "$SYM_WARN" "$RESET" "$1"; }
err()   { printf '  %b%s%b %s\n' "$RED" "$SYM_ERR" "$RESET" "$1"; }
ok()    { [[ "$MUSTER_QUIET" == "true" ]] && return; printf '  %b%s%b %s\n' "$GREEN" "$SYM_OK" "$RESET" "$1"; }
info()  { [[ "$MUSTER_QUIET" == "true" ]] && return; printf '  %b%s%b %s\n' "$ACCENT" "$SYM_INFO" "$RESET" "$1"; }
debug() { [[ "$MUSTER_VERBOSE" != "true" ]] && return; printf '  %b%s%b %s\n' "$DIM" "$SYM_DEBUG" "$RESET" "$1"; }

# Follow-up line under an error:      Try: muster fleet --help
try_hint() { printf '    %bTry:%b %s\n' "$DIM" "$RESET" "$1"; }

# "Next:" block after a successful action. Args: cmd desc [cmd desc ...]
# Commands are padded to one column so the descriptions line up. A pair
# "@Title" "" starts another section (same column), e.g. "@Later" "".
next_hints() {
  [[ "$MUSTER_QUIET" == "true" ]] && return 0
  (( $# < 2 )) && return 0
  local w=0 a i=1
  for a in "$@"; do
    (( i % 2 == 1 ))  && [[ "$a" != @* ]] && (( ${#a} > w )) && w=${#a}
    i=$(( i + 1 ))
  done
  printf '\n  %bNext:%b\n' "$BOLD" "$RESET"
  while (( $# >= 2 )); do
    if [[ "$1" == @* ]]; then
      printf '\n  %b%s:%b\n' "$BOLD" "${1#@}" "$RESET"
    else
      printf '    %s%*s  %b%s%b\n' "$1" $(( w - ${#1} )) "" "$DIM" "$2" "$RESET"
    fi
    shift 2
  done
}
