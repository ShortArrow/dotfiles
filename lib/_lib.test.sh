#!/usr/bin/env bash
# Exercise set_dotfile_links in lib/_lib.sh against throwaway dotfiles roots.
#
# Each case sources the library in a subshell, because the library turns on
# errexit and a failing call ends the shell that sourced it.
set -u

lib="$(cd "$(dirname "$0")" && pwd)/_lib.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail=0

# run <root> <tool>: call set_dotfile_links; leaves $status and $err.
run() {
  local root="$1" tool="$2"
  err="$( (HOME="$work/home"; source "$lib"; set_dotfile_links "$tool" "$root") 2>&1 >/dev/null )"
  status=$?
}

expect() {
  local name="$1" want_status="$2" want_err="$3"
  if [[ "$want_status" == 0 && "$status" -ne 0 ]] || [[ "$want_status" != 0 && "$status" -eq 0 ]]; then
    echo "FAIL $name: exit $status, wanted ${want_status}"; fail=1; return
  fi
  if [[ -n "$want_err" && "$err" != *"$want_err"* ]]; then
    echo "FAIL $name: stderr lacks '$want_err': $err"; fail=1; return
  fi
  echo "PASS $name"
}

os="$(source "$lib"; dotfile_os)"
mkdir -p "$work/home"

# Given a root with no dotfm.toml, the call stops and names the file.
mkdir -p "$work/no-registry"
run "$work/no-registry" demo
expect "missing dotfm.toml stops" 1 "dotfm.toml not found"

# Given a registry that does not declare the tool, the call stops and names it.
mkdir -p "$work/other-tool/demo"
: > "$work/other-tool/demo/rc"
cat > "$work/other-tool/dotfm.toml" <<EOF
[tools.other]

[[tools.other.links]]
src = "demo/rc"
dst.$os = "\$HOME/.otherrc"
EOF
run "$work/other-tool" demo
expect "undeclared tool stops" 1 "demo"

# Given a declared tool, the link is made and the call succeeds.
mkdir -p "$work/declared/demo"
: > "$work/declared/demo/rc"
cat > "$work/declared/dotfm.toml" <<EOF
[tools.demo]

[[tools.demo.links]]
src = "demo/rc"
dst.$os = "\$HOME/.demorc"
EOF
run "$work/declared" demo
expect "declared tool links" 0 ""
[[ -e "$work/home/.demorc" ]] || { echo "FAIL declared tool links: $work/home/.demorc missing"; fail=1; }

# Given a registry saved with CRLF line ends, the tool is declared, its
# platforms are read and its link is made.
printf '[tools.demo]\r\nplatforms = ["%s"]\r\n\r\n[[tools.demo.links]]\r\nsrc = "demo/rc"\r\ndst.%s = "$HOME/.crlfrc"\r\n' "$os" "$os" > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "CRLF registry links" 0 ""
[[ -e "$work/home/.crlfrc" ]] || { echo "FAIL CRLF registry links: link missing"; fail=1; }

printf '[tools.demo]\r\nplatforms = ["no-such-os"]\r\n\r\n[[tools.demo.links]]\r\nsrc = "demo/rc"\r\ndst.%s = "$HOME/.crlfskippedrc"\r\n' "$os" > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "CRLF registry for another platform skips" 0 ""
[[ ! -e "$work/home/.crlfskippedrc" ]] || { echo "FAIL CRLF registry for another platform skips: link was made"; fail=1; }

# Given a registry that starts with a UTF-8 byte order mark, the first line
# is still a header.
printf '\357\273\277[tools.demo]\n' > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "BOM before the only header declares" 0 ""

printf '\357\273\277[[tools.demo.links]]\nsrc = "demo/rc"\ndst.%s = "$HOME/.bomrc"\n' "$os" > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "BOM before the links header links" 0 ""
[[ -e "$work/home/.bomrc" ]] || { echo "FAIL BOM before the links header links: link missing"; fail=1; }

# Given a registry that names the tool only in comments and in a value, the
# call stops: only a table header declares a tool.
cat > "$work/declared/dotfm.toml" <<EOF2
# [tools.demo] was removed
#[[tools.demo.links]]
[tools.other]
note = "[tools.demo] and [[tools.demo.links]] are gone"
EOF2
run "$work/declared" demo
expect "tool named only in a comment or value stops" 1 "demo"

# Given a tool declared only by its links table, indented and followed by a
# comment, the call links.
cat > "$work/declared/dotfm.toml" <<EOF2
  [[tools.demo.links]]  # no [tools.demo] header
src = "demo/rc"
dst.$os = "\$HOME/.linksonlyrc"
EOF2
run "$work/declared" demo
expect "tool declared by its links table links" 0 ""
[[ -e "$work/home/.linksonlyrc" ]] || { echo "FAIL tool declared by its links table links: link missing"; fail=1; }

# Given a header followed at once by a comment, the tool is declared.
printf '[tools.demo]#c\n' > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "header with an unspaced comment declares" 0 ""

# Given an indented header, its platforms are read.
printf '  [tools.demo]\n  platforms = ["no-such-os"]\n[[tools.demo.links]]\nsrc = "demo/rc"\ndst.%s = "$HOME/.indentedrc"\n' "$os" > "$work/declared/dotfm.toml"
run "$work/declared" demo
expect "indented header's platforms are read" 0 ""
[[ ! -e "$work/home/.indentedrc" ]] || { echo "FAIL indented header's platforms are read: link was made"; fail=1; }

# Given a # after an escaped quote inside a string, the registry's lines keep
# it, and drop the comment after the string.
got="$(printf '  src = "a\\"b#c"  # d\n' > "$work/escaped.toml"; source "$lib"; dotfile_registry_lines "$work/escaped.toml")"
if [[ "$got" == 'src = "a\"b#c"' ]]; then echo "PASS escaped quote keeps the # after it"; else echo "FAIL escaped quote keeps the # after it: got [$got]"; fail=1; fi

# Given a # inside a single-quoted string, which TOML reads literally, the
# registry's lines keep it, whichever quote the other kind of string holds.
cat > "$work/literal.toml" <<'TOML'
platforms = ['w#x', "linux"]  # d
a = 'x"y#z'  # d
b = "it's #1"  # d
TOML
got="$(source "$lib"; dotfile_registry_lines "$work/literal.toml")"
want='platforms = ['"'"'w#x'"'"', "linux"]
a = '"'"'x"y#z'"'"'
b = "it'"'"'s #1"'
if [[ "$got" == "$want" ]]; then echo "PASS single-quoted string keeps its #"; else echo "FAIL single-quoted string keeps its #: got [$got]"; fail=1; fi

# Given a declared tool for another platform only, the call skips and succeeds.
cat > "$work/declared/dotfm.toml" <<EOF
[tools.demo]
platforms = ["no-such-os"]

[[tools.demo.links]]
src = "demo/rc"
dst.$os = "\$HOME/.skippedrc"
EOF
run "$work/declared" demo
expect "other-platform tool skips" 0 ""
[[ ! -e "$work/home/.skippedrc" ]] || { echo "FAIL other-platform tool skips: link was made"; fail=1; }

exit "$fail"
