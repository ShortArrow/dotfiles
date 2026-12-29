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
if [ -n "$py" ] && [ -f "$dir/pretooluse.py" ]; then
  # Not exec: a python that starts and fails (a broken shim, an entry with a syntax error) leaves
  # its exit code non-zero, and then the old body below answers instead of nobody.
  if out=$(printf '%s' "$input" | "$py" "$dir/pretooluse.py" --only machine-guards); then
    [ -z "$out" ] || printf '%s\n' "$out"
    exit 0
  fi
fi
if [ -f "$dir/legacy-checks/check-machine-guards.sh" ]; then
  printf '%s' "$input" | bash "$dir/legacy-checks/check-machine-guards.sh"
  exit $?
fi
echo "check-machine-guards.sh: neither pretooluse.py (with python) nor legacy-checks/check-machine-guards.sh found beside $self" >&2
exit 2
