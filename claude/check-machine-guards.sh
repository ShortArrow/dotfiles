#!/usr/bin/env bash
# The machine-guards check lives in pretooluse.py, which runs it with the other command
# checks in one process; this name stays for its own tests and for settings that
# still list the checks one by one.
#
# The installed copy of this file is a link into the dotfiles checkout, so the
# folder it is started from is the home folder's, which may not hold pretooluse.py
# yet. The files are looked up beside the real place of the link instead, and the
# old body in legacy-checks/ answers when the entry is absent or python is. A
# check that cannot be run at all refuses (exit 2): a guard that fails silently
# is the failure this file exists to avoid.
self=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]}")
dir=$(dirname "$self")
py=$(command -v python || command -v python3)
input=$(cat)
if [ -n "$py" ] && [ -s "$dir/pretooluse.py" ]; then
  # Not exec: a python that starts and fails (a broken shim, an entry with a syntax error) leaves
  # its exit code non-zero, and then the old body below answers instead of nobody.
  # The entry's first line says it ran: an entry cut short, or a python that only exits 0, says nothing.
  if out=$(printf '%s' "$input" | "$py" "$dir/pretooluse.py" --only machine-guards) && [ "${out%%$'\n'*}" = pretooluse-ran ]; then
    out=${out#pretooluse-ran}
    out=${out#$'\n'}
    [ -z "$out" ] || printf '%s\n' "$out"
    exit 0
  fi
fi
if [ -f "$dir/legacy-checks/check-machine-guards.sh" ]; then
  # The old body reads the command with jq and passes when jq gives nothing: refuse instead.
  if ! printf '{}' | jq -e . >/dev/null 2>&1; then
    echo "check-machine-guards.sh: jq, which the old body reads the command with, does not work, so this command is refused instead of passing unchecked" >&2
    exit 2
  fi
  printf '%s' "$input" | bash "$dir/legacy-checks/check-machine-guards.sh"
  exit $?
fi
echo "check-machine-guards.sh: neither pretooluse.py (with python) nor legacy-checks/check-machine-guards.sh found beside $self" >&2
exit 2
