#!/usr/bin/env bash
# PreToolUse guard: a signed git operation whose passphrase is not cached.
#
# Reads the hook's tool_input JSON on stdin. Prints a deny verdict and exits 0
# when the guard fires; prints nothing otherwise. Silence is the allow verdict.
#
# Signing on this machine is GPG through gpg-agent, and the passphrase cache
# expires (gpg-agent.conf: max-cache-ttl). A tool call cannot open pinentry,
# so `git commit` then fails with "gpg failed to sign the data" and the
# session asks the user to unlock the key and report back — every day, in
# prose, after a failed attempt. The hook signs a throwaway text first, with
# the repository's key and --pinentry-mode error, so the attempt fails
# instead of prompting; the state is known before the commit runs, and the
# deny reason carries the one command that fixes it. The agent's per-keygrip
# cached flag (`keyinfo --list`) is not consulted: GnuPG 2.5 was seen to sign
# without prompting while the flag reported the signing keygrip uncached.
#
# The fix is the user typing `! git unlock` (git/unlock.sh), which takes the
# key from user.signingkey and gpg from gpg.program, so it unlocks the key
# and the agent that git itself uses. The reason names no gpg line: a line
# handed to the user is one the user can mistype, and check-gpg-clearsign.pl
# refuses the agent running one.
set -u

input="$(cat)"
command_line=$(printf '%s' "$input" | jq -r '.tool_input.command // ""')
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""')

deny() {
  jq -nc --arg reason "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $reason
    }
  }'
  exit 0
}

# Only subcommands that may create a signed object are probed; `git tag` is
# matched by name, so a tag listing is probed too. Pushes pass.
printf '%s' "$command_line" | grep -Eq '(^|[;&|] *)git +(commit|merge|tag|rebase|cherry-pick|revert|am)\b' || exit 0
printf '%s' "$command_line" | grep -Eq -- '--no-gpg-sign|--no-sign|gpgsign=false' && exit 0

[ -n "$cwd" ] && cd "$cwd" 2>/dev/null
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
[ "$(git config --get commit.gpgsign)" = "true" ] || exit 0
[ "$(git config --get gpg.format 2>/dev/null || echo openpgp)" = "openpgp" ] || exit 0
key=$(git config --get user.signingkey)
[ -n "$key" ] || exit 0          # the pre-commit hook explains that case

gpg=$(git config --get gpg.program)
[ -n "$gpg" ] || gpg=gpg

"$gpg" --batch --with-colons -K "$key" >/dev/null 2>&1 || exit 0   # an unknown key is git's error to report, not this guard's

echo test | "$gpg" --batch --pinentry-mode error --local-user "$key" --clearsign >/dev/null 2>&1 && exit 0

deny "The GPG passphrase for signing key $key is not cached in gpg-agent, so this signed operation would fail: a tool call cannot open pinentry. Ask the user to run ! git unlock in the prompt (the leading ! runs it in the session, where pinentry can open; if the git unlock alias is missing, it is git/unlock.sh in the dotfiles repository), then retry this command unchanged. Do not run gpg yourself, do not hand the user a gpg line to type, and do not disable signing."
