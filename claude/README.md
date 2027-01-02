# Claude Code

This directory holds `CLAUDE.md`, the statusline and the notify hook. The
symlinks are declared in [`dotfm.toml`](../dotfm.toml).

## Skills

Skills are **not** in this repository. They moved to
[ShortArrow/skills](https://github.com/ShortArrow/skills) and install as
marketplace plugins, so a new machine needs a command rather than a second
clone.

```
claude plugin marketplace add ShortArrow/skills
claude plugin install screenshot-skills@shortarrow-skills
claude plugin install writing-skills@shortarrow-skills
claude plugin install engineering-skills@shortarrow-skills
```

They were moved out because they are not configuration. `dotfm` declares
where a config file belongs on disk; a skill is an instruction an agent
reads, versioned and shared on its own terms.

## Other marketplaces

Third-party skill collections are added the same way rather than vendored
here — copying them would mean carrying their licences and their update
cadence.

```
claude plugin marketplace add anthropics/skills
claude plugin marketplace add nanaism/yomiyasu
claude plugin install yomiyasu@yomiyasu
```

The list of collections worth knowing about is kept with the skills, in
[ShortArrow/skills](https://github.com/ShortArrow/skills#other-marketplaces),
so there is one copy of it.

## Where a hook lives

A hook that turns a skill's rule into a check, and holds for anyone who
uses that skill, lives in
[ShortArrow/skills](https://github.com/ShortArrow/skills) and ships in the
same plugin as the skill. A hook that rests on one person's arrangements —
a command of their own, a particular machine or path, an employer's rules —
lives here, and so does every registration in `settings.json`. No hook is
kept in both places.

## Settings

`settings.json` is not linked — it accumulates per-machine permission
entries. [`settings.sample.json`](settings.sample.json) holds the keys worth
carrying to every machine, and `setup.ps1` merges them in: a key the sample
declares wins, a key it says nothing about is left alone, and `permissions`
is never touched. The file is backed up before it is rewritten, and an apply
that would change nothing says `noop`.

[`env.sample`](env.sample) does the same for the environment, but is copied
by hand — it carries a secret.

The sample declares that nothing this repository publishes carries an
attribution trailer or a session link, both by setting `attribution` and by
`PreToolUse` hooks that refuse a `git commit` or a `gh` command whose body
contains one. The setting alone was not enough: `attribution.sessionUrl`
only governs commits made from web and Remote Control sessions.

The hooks match on the body, not on the subcommand, so `gh pr list` and
`gh api` pass untouched while `issue`, `release` and `gist` are covered
without naming each one. A commit or a pull request title may still say
"claude" — only the trailer forms and the session URL are refused.

Both shells are covered, because this same file turns the PowerShell tool
on with `CLAUDE_CODE_USE_POWERSHELL_TOOL`. A guard on `Bash` alone leaves
`git commit` reachable through the other tool, which is the failure that
looks installed and is not.

Neither entry carries an `if`; both call
[`pretooluse.py`](pretooluse.py), whose attribution check decides the command
shape itself. `if` takes a permission rule, and a rule naming a tool that
does not accept one would fail by never firing — silently, which is the one
outcome a guard may not have.

`pretooluse.py` is the one `PreToolUse` hook for both shells, replacing six hook processes with one process: attribution, machine guards, `gpg --clearsign`, signing-key cache, Japanese body, and the decision model (the old six ran side by side with the signing-key cache listed before `gpg --clearsign`; the two swap places, so a command that both checks refuse now shows the `gpg --clearsign` reason, and the verdict is the same); the first refusal wins. The five old shell/Perl checks remain as thin `--only <check>` shims (33 to 37 lines each); `check-gh-body.py` is loaded as a module by the entry. An absent or empty entry, missing Python, missing marker, or other non-zero entry exit runs the old checks; a GNU-timeout exit 124/137 instead refuses with exit 2, runs no old checks, and logs nothing. When the old checks run, the fallback writes `~/.claude/pretooluse-fallback.log`; after they finish without an earlier refusal, it prints the once-per-session message only when jq finds a non-empty `session_id`, using a told-file containing one session ID so alternating sessions are told again.

The legacy-checks folder keeps the old scripts, and `pretooluse.equivalence.test.py` sends every command of the old suites to both old and new code and requires the same verdict and words. Delete both once the new code has been in use long enough to trust.

The entry has a 25-second budget. Each git or gpg call gets at most 8 seconds; signing-key cache gets 12 seconds in total, the Japanese-body check gets 8 seconds, and the decision model's curl gets at most 3 seconds or the time remaining. A mandatory check that cannot finish refuses with a way out; an optional check gives no verdict and the later checks continue. GNU `timeout -k 1 27` caps the entry only when GNU timeout is found as `*/bin/timeout`; otherwise the entry has no cap of its own and keeps only its internal 25-second budget. The fallback's 26-second total is counted from the start of the hook command, so time used by the entry is not available again. With GNU timeout, a mandatory fallback step may use all of the time left of the 26-second total, and only an optional step is also capped at 8 seconds; without GNU timeout, fallback commands run without their own timeout until the hook's 60-second timeout. Mandatory fallback checks refuse on failure or no time; optional checks are skipped, except that a missing `check-gh-body.py` refuses. A check that raises inside the entry also refuses. These limits can be lowered with `PT_ENTRY_LIMIT` and `PT_FALLBACK_LIMIT`.

Both PreToolUse command hooks in `settings.sample.json` carry `"onFailure": "block"`: per the public hooks page a PreToolUse command hook that times out, exits with a code other than 0 or 2, fails to start or prints unparsable JSON lets the call go ahead unless the entry says onFailure "block" (needs Claude Code v2.1.295 or later; unknown-key behaviour of older versions not known here); both entries carry the key, so now such a failure blocks the command; the wrapper's own exits are only 0 and 2, so the new blocks come from outside it (bash cannot start, the 60-second limit, a crash, unparsable output). The way out that does not depend on Claude Code is to edit ~/.claude/settings.json outside Claude Code (another terminal or editor) and remove the `onFailure` line or the hook; the user's `!` prefix is the user's own shell command and skips hooks in this setup as the repository notes assume (inferred: the hooks page text read for this change does not say so). On 2026-12-31 on this machine, Claude Code 2.1.358, one run each with `claude -p` and a throwaway settings file passed by `--settings` from a temporary folder (no change to the home settings): a PreToolUse Bash command hook `sleep 12` with timeout 2, with `"onFailure": "block"` the Bash command did not run (no marker file); without the key it ran (marker file written). One run each; versions before 2.1.295 not run; the repository's own wrapper was not part of that run; the test in the repository pins only the presence of the key.

When a mandatory check cannot run, times out, or is broken, the refusal from claude/pretooluse.py or the hook command in claude/settings.sample.json tells the agent to retry and have the user look if refused again, so momentary failures need no person. The user is still needed if a check stays broken, or when git or gpg is not found in an absolute PATH folder or a configured gpg.program does not exist (those messages ask for the user immediately). Claude Code's own messages (60-second hook limit, crash) are unchanged.

An empty hook input is refused with exit 2 and a retry message. If git or gpg is found but fails to start, it is treated as a passing fault and refused with a retry message, while a missing git or gpg is reported as not found. Because git is used to read the repository signing setting, git is looked up before that setting is read, so when git is not found in an absolute PATH folder, even a commit in a repository that does not sign is refused.

What is lost: the Japanese-body check has 8 seconds where it had 10 on main; it and the decision model share the entry's 25-second budget and may give no verdict when it is spent; the key onFailure was run once live (see the onFailure paragraph) and the repository's test pins only its presence.

If the entry cannot read the input as one JSON object—because it is not JSON, is not an object, has a second document, or contains an integer too large for Python—it exits 1 without `pretooluse-ran`, so the old bodies run; the decision-model command is truncated to 8000 characters.

The entry leaves a plain `SYSTEMONE_LOG=~/path` value literal only while every non-empty, non-comment line of the settings file is plain `KEY=VALUE`; a line containing `$`, `;` or similar shell syntax makes the entry source the whole file through bash, which also expands `~`. The entry does not apply an `export http_proxy=` line from the decision-model settings file to its curl call; the old shell did. The entry does not read unusual `SYSTEMONE_KEEP_ALIVE` values such as `nan` or `1_000` as the old shell did; it reads them as Python reads numbers. The entry does not handle a command ending in two carriage returns as the old shell did. The entry does not write probabilities in the old shell's format (`0.950`); it writes them as Python does (`0.95`).

Two cases are stricter than before, only while the entry itself is broken: if WSL's bash comes first on PATH, the old-checks fallback refuses every command; and if jq is reachable only through a mise shim in a folder with an untrusted `mise.toml`, the fallback refuses every command. A session refused for every command still has the `!` prefix (inferred; see the `onFailure` paragraph).

The entry now refuses a signed operation when git or the gpg program is not in an absolute PATH folder. This is a new refusal, stricter than the old script when the program is missing; it closes the case where the old script ran a program found through a relative PATH entry or the working folder, and the entry never runs such a program.

If `git config gpg.program` is set to a full path that no longer exists, every signed commit is refused. The message names the configured path and says to correct `gpg.program` or run the command with the `!` prefix (inferred; see the `onFailure` paragraph).

A cwd that cannot be converted in time refuses the signed operation instead of allowing it through unchecked. In particular, a cygpath conversion that does not answer in time ends the mandatory signing-key check with no verdict, and the mandatory check therefore refuses.

The machine guards are stricter than under Git for Windows' grep: a command spelt with the long s (U+017F) or the Kelvin sign (U+212A) counts as the same word as one spelt with s or k, because GNU grep `-i` folds them in a UTF-8 locale and the old script ran under it. The comparison test skips new-only refusals containing those two characters, so it does not itself show what GNU grep folds; the Linux CI leg, where the old script is GNU grep, does. The `gpg --clearsign` and `cmd /K` matching follows Perl's folding of the same two characters. Python's case-insensitive match also treats the dotless i and the dotted capital I as i there, which Perl does not; that only refuses more, and is left because it fails closed.

After a refusal, the entry writes and flushes the refusal first, then runs the decision-model check only for its log line, for about 3.5 seconds and only while that much of its 25-second budget remains; its answer cannot change the refusal and failures are ignored.

The old hooks each had Claude Code's default limit, except the Japanese-body hook with 10 seconds and the decision-model hook with 3 seconds. The one entry has one 60-second limit for everything, with the internal budget described above.

When the entry does not answer, the old checks run; a mandatory old check that cannot run refuses with exit 2 and `The command check could not run (...)`, naming the failed command but not why it failed, because that message is printed for any non-zero status. A missing `check-gh-body.py` refuses with `check-gh-body.py is missing` only after the four mandatory fallback steps have passed silently; if one of those steps fails first, the message is `The command check could not run (...)`. A missing decision-model script does not refuse. Before this fallback, a missing Bash script exited 127 and was non-blocking, while a missing Perl or Python script exited 2 and blocked. The old bodies of attribution, machine-guards and gpg-cache pass silently when their own jq or grep fails; this draft does not change that. The `check-*.sh` shims probe jq and refuse with exit 2 only when the entry did not answer (Python or `pretooluse.py` unusable, or input the entry cannot read); when the entry answers, they do not probe jq, and they do not cover a grep failure or jq failing only on the real input. The hook command's fallback runs the attribution, machine-guards and gpg-cache shims, and runs `check-gpg-clearsign.pl` directly, with no jq probe. The way out remains the `!` prefix (inferred; see the `onFailure` paragraph); `dotfm add claude --apply` only relinks files, so use `!` commands to install or restore prerequisites, or restore `~/.claude/settings.json` from the setup.ps1 backup. Where GNU timeout is absent—or a Windows `timeout.exe` is found first on PATH, even when GNU timeout is installed—the wrapper collects output until the entry exits and the fallback steps are uncapped, so the harness's 60-second hook limit applies, besides the entry's own 25-second budget and the fallback's 26-second check between steps; what the harness does at that limit is stated in the `onFailure` paragraph above.

The fallback runs the old checks in this order: attribution, machine guards, gpg-clearsign, gpg-cache (mandatory: a check that cannot run or finish refuses), then the Japanese-body check and the decision model (optional).

The installed hook files are links into the checkout. The order is: merge main into the checkout that the home folder's links point to; run `dotfm apply` to link `pretooluse.py` into `~/.claude`; then run `setup.ps1` to write the one-entry settings. Merging on GitHub alone changes nothing in the home folder. A copied shim, rather than a link, has nothing beside it and refuses. A session refused for every command still has the `!` prefix (inferred; see the `onFailure` paragraph).

To undo the change, revert the merge in that checkout, then run `setup.ps1` to write the old settings from the old sample. Between the revert and `setup.ps1`, the one-entry command falls back to the old names; after `setup.ps1`, the old settings no longer call the entry at all. The links may dangle, and a copied shim has nothing beside it and refuses. A session refused for every command still has the `!` prefix (inferred; see the `onFailure` paragraph).

Timing measured on 2026-12-30 on the owner's Windows 11 machine with Git for Windows, using `bash -c '<command>'` as Claude does, 15-run medians with the machine lightly loaded: six old hooks took 1437–1710 ms of process time versus 161–209 ms for the entry, while Claude's displayed wait fell only modestly, from 489–615 ms for the slowest old hook to 415–494 ms for the complete new wrapper; the main saving is process time and process starts, not a dramatic reduction in displayed wait.

The section above, down to the timing, and the three paragraphs on the settings merge below it were written by Codex (OpenAI, `codex exec`) from the code and the test results; Claude corrected one clause on the old hooks' time limits and narrowed two clauses on the jq probe and on optional checks; two clauses on the `!` prefix in the `onFailure` paragraph were repaired by Claude after a Codex rewrite; the paragraph on what a refusal asks of the agent is agy's, with "mandatory" added by Claude; the sentence on the fallback step limits was rewritten by agy, and the paragraph on empty input and git that fails to start is agy's. The refusal message for a missing `check-gh-body.py` in `settings.sample.json` was written by Claude and left unchanged when Codex was asked to rewrite it. The comments and docstring paragraphs added to the entry and to the merge script were written by Codex; the test names, test messages and the docstring of `assert_refused` were written by Claude and no other model read them.

Hooks are merged by entry, with identity equal to event + matcher + command; `settings.hooks.applied.json` holds the sample's hooks from the previous apply.

`claude/settings.hooks.legacy.json` lists the six old guard entries, and on every apply those entries count as the repository's whether or not a record exists, so an apply made before the list existed still removes them when the sample no longer carries them. A kept hook that only respells a repository hook, this sample's or the list's, in spacing, quotes or slash direction, or sits under another matcher, stays and draws a warning.

Two older kinds of entry are not in the list and stay: `bash ~/.claude/check-remote-schtasks.sh` under Bash and PowerShell, and the earlier inline jq attribution hooks. Retirement removes an owned entry once the sample no longer carries it, with no check that a successor exists. A call without a record path replaces whole.

## The signing key expires

`gpg-agent.conf` caches the passphrase for eight hours, so once a day a
signed commit from a session fails with `gpg failed to sign the data`:
a tool call has no way to open pinentry. Left to prose, the session
tried the commit, read the failure, and asked the user to unlock the key
and report back. [`check-gpg-cache.sh`](check-gpg-cache.sh) tries
first: it signs a throwaway text with the repository's key and
`--pinentry-mode error`, which fails rather than prompts, so the hook
knows before the commit runs. The agent's per-keygrip cached flag is not
read; GnuPG 2.5 was seen signing without a prompt while the flag reported
the signing keygrip uncached. The deny reason sends the user to one
command, typed in the prompt:

```
! git unlock
```

The `!` runs it in the session, where pinentry can open, and the agent
caches the passphrase for the next eight hours. `git unlock` is an alias
for [`git/unlock.sh`](../git/unlock.sh), which a machine without the alias
can run directly. It takes the key from the repository's
`user.signingkey` and gpg from `gpg.program`, so it unlocks the key the
repository signs with, in the agent git uses; in Git Bash on Windows a
bare `gpg` or `gpg.exe` is MSYS's `/usr/bin/gpg`, with its own home and
agent, and an unlock typed with it caches nothing git can use. The reason
names no gpg line for the user to type, and
[`check-gpg-clearsign.pl`](check-gpg-clearsign.pl) refuses the agent
running one.

The hook takes the key from the repository's `user.signingkey` and gpg
from `gpg.program`, and stays silent for reads, pushes, `--no-gpg-sign`,
repositories that do not sign, a key missing from the keyring, and
directories outside a repository. It runs on both shells, for the same
reason as the attribution guard.
[`check-gpg-cache.test.sh`](check-gpg-cache.test.sh) fakes gpg with a
script that signs only while an environment variable is set and logs its
arguments, so it runs without a key, without touching the real agent,
and checks that the trial names the signing key.

Keeping the gate in a script is also what makes it testable. Run
[`check-attribution.test.sh`](check-attribution.test.sh): it pipes a
`tool_input` at the script and reads the verdict, over the trailer forms,
the bare session URL, a clean commit, dependabot's lowercase
`Co-authored-by:`, and the searches — `git log --grep`, `grep` — that carry
the pattern as a search term and have to keep working. That last case is not
hypothetical: the pattern was grepped for in this repository while the guard
was being written.

## The passphrase is the user's to type

The signing passphrase is cached by the user typing `! git unlock`
([`git/unlock.sh`](../git/unlock.sh)), which takes the key and gpg from the
repository's own config. [`check-gpg-clearsign.pl`](check-gpg-clearsign.pl)
refuses a shell command that runs gpg with `--clearsign` or `--clear-sign`
— `gpg`, `gpg2`, `gpg.exe` by name or path, the `gpg.program` that
`git config` prints, or a variable named `gpg` — and its reason says the
user enters the passphrase with `! git unlock`, and the agent does not
type it. `git unlock` itself passes: its script uses `--clearsign`, but
the line the agent runs does not. The line is split into segments outside
quotes and each is judged by its leading command, so a commit message, a
`grep` pattern or an `echo` that mentions `--clearsign` passes. It runs on
both shells, and [`check-gpg-clearsign.test.sh`](check-gpg-clearsign.test.sh)
holds the shapes it refuses and lets through, and the reason's wording.

## Scheduled tasks on an ssh host

A scheduled task on a remote Windows host is registered by a script sent
with `scp`, and ssh runs only the line that starts it. The check that
refuses a task command on the ssh line is `check-ssh-task-registration.sh`,
which ships with the `engineering-skills` plugin of
[ShortArrow/skills](https://github.com/ShortArrow/skills), so it is not
kept here.

## Commands refused, confirmed or logged where the policy guard is enabled

[`check-command-policy.pl`](check-command-policy.pl) runs only on the
machines that enable it. It reaches a machine through its own dotfm tool,
`claude-command-policy`, enabled per machine, and it is registered by hand
in that machine's `settings.json` for both shells; `settings.sample.json`
does not carry it, because the sample travels to every machine.

| Level | Decision | Commands |
|---|---|---|
| ERROR | deny | `-ExecutionPolicy Bypass`, `Set-ExecutionPolicy Bypass`, on this machine or on an `ssh` line; `schtasks /create`, `/change`, `/delete`; `Register-ScheduledTask`; `powershell` or `pwsh` with `-EncodedCommand` (`-enc`, `-ec`, `-e`); `sc create`, `New-Service`; `wmic process call create`, `Invoke-CimMethod` or `Invoke-WmiMethod` on `Win32_Process` `Create` |
| WARN | ask | `Invoke-Command`, `Enter-PSSession`, `New-PSSession`; `psexec`; `Start-Process -Verb RunAs`; a write to `CurrentVersion\Run` or `RunOnce`; a write to `Start Menu\Programs\Startup` |
| INFO | log, allow | a command run over `ssh` that names `powershell`, `schtasks`, `wmic` or `sc create` |

Every hit, at every level, appends one line to
`~/.claude/logs/command-policy.log` (time, level, labels, command), or to
`$CLAUDE_COMMAND_POLICY_LOG` when that is set.

A rule fires on the command a segment runs. The line is split at `;`,
`&`, `|`, parentheses, braces and newlines that stand outside quotes, and
each segment is judged by its leading command, looking through `$x =`,
`&`, `sudo`, `cmd /c` and `Start-Process`. A quoted string, a commit
message, a `grep` pattern or an `echo` that only mentions a word matches
nothing. A here-document body counts as commands only when it feeds a
shell. Reads stay open: `schtasks /query`, `reg query` on the Run key, a
listing of the Startup folder.

A segment led by `ssh` runs on another machine, so it is only logged here,
except `-ExecutionPolicy Bypass`, which is refused on the `ssh` line too;
the rest of what it may do there is that host's policy and the plugin's
ssh task check above. The hook reads the command line and nothing else: the body of a
script sent with `scp`, or of any `.ps1` started with `-File`, is not seen.

A script sent with `scp` carries no `Zone.Identifier`, so it runs under
`RemoteSigned` and never needs `Bypass`; the refusal says so, and says to
read `Get-ExecutionPolicy -List` on the host first. Start it in the form
its host's policy calls for:

- A host whose `LocalMachine` policy is `RemoteSigned` takes the script as
  is: `ssh <host> powershell -NoProfile -File <script>`. Tried 2026-11-20
  on Windows PowerShell 5.1: the script ran with no policy on the line, and
  the file arrived with no `Zone.Identifier` stream.
- A host whose every scope is `Undefined` falls back to Windows' default,
  `Restricted`, so the policy is named on the line:
  `ssh <host> powershell -NoProfile -ExecutionPolicy RemoteSigned -File
  <script>`. Tried 2026-11-20 on Windows PowerShell 5.1: the script ran,
  and the file arrived with no `Zone.Identifier` stream.

[`check-command-policy.test.sh`](check-command-policy.test.sh) holds one
corpus per level and the mentions that must pass.

## A second opinion on shell commands

[`judge-command.sh`](judge-command.sh) sends each shell command to a
SystemOne model served by a local Ollama (`POST <base>/v1/systemone`)
with two yes/no questions: is it hard to undo, and does it reach
outside this machine. It records both probabilities, and it can turn a
high one into a confirmation. That is all it may do.

- **Only `ask`, never `allow` or `deny`.** A probability says how
  concentrated the model's answer is, not whether the answer is right.
  Commands that must never run are refused by deterministic hooks, which
  the model sits beside and never replaces.
- **Off unless the machine opts in.** The endpoint is one machine's
  arrangement, and the sample travels to every machine. The hook reads
  `~/.claude/systemone.env` (or the environment) and does nothing without
  `SYSTEMONE_BASE_URL` and `SYSTEMONE_MODEL`, so a machine that cannot reach the model sends nothing
  and waits for nothing. The `env` block of the sample is not the place:
  the merge replaces it whole.
- **It asks the person, not the agent.** A judge that stops the agent and
  makes it redo work changes an open-ended loop in ways no log explains;
  a confirmation leaves the agent's plan alone and puts one question in
  front of the user. Whether that question earns its place is decided by
  the log: a command the model rates high that Claude Code's own
  permission prompt already stops gains nothing from a second prompt.
- **Recording first.** The default mode only appends to
  `~/.claude/systemone-log.jsonl`. Ask mode needs a cutoff as well, and there
  is no default one: a cutoff is read off this machine's own log, not
  borrowed from someone else's examples.
- **Fails open.** A timeout (1.5 s for the request, 3 s for the hook), an
  unreachable host, or a reply that is not the API's all end in silence.

A machine that serves the model with Ollama, for example:

```
SYSTEMONE_BASE_URL=http://<host>:11434
SYSTEMONE_MODEL=tev1:4b
SYSTEMONE_KEEP_ALIVE=-1
# SYSTEMONE_MODE=ask
# SYSTEMONE_ASK_AT=<from the log>
```

`SYSTEMONE_KEEP_ALIVE` keeps the model loaded, since a reload costs seconds
where an answer costs tenths. The hook sends no credential: the endpoint
is an Ollama on a machine of this user's, not a hosted service. What the model cannot judge is what the command text does not
show: a script or a container that posts somewhere looks harmless. The
model reads the words, and the deterministic hooks stay the floor.
[`judge-command.test.sh`](judge-command.test.sh) puts a fake `curl` on
`PATH`, so it runs without a model.

## Japanese bodies go through yomiyasu

[`check-gh-body.py`](check-gh-body.py) runs before `gh pr` and `gh issue`
`create`, `edit` and `comment`. A body that is at least 5% kana and kanji has
to come from `--body-file`, and the file has to pass yomiyasu's
`yomiyasu_check.py verify --final -`, run in the directory a leading `cd`
moves to (the session's directory otherwise) against
the yomiyasu that `installed_plugins.json` names. verify only reads the run
record, so the check costs no attempt. An inline Japanese `--body` is refused
with the fix; an English body is left alone. When yomiyasu, Python or an
answer is missing, the command goes through, as the other guards do. The
reason names the rule that fired and the fix in one line.

`python claude/check-gh-body.test.py` needs nothing installed: it replaces
verify with a stub.

The record verify reads is written by `yomiyasu_check.py run`, and that script
sits under `~/.claude/plugins`. attack-guard's `claude-path` rule refuses an
agent that runs a script from a folder whose name contains `claude`, so an
agent could never produce the record. [`scripts/yomiyasu-run.py`](../scripts/yomiyasu-run.py)
is the command it can type instead, where dotfm links it (`~/.local/bin`):
`python "$HOME/.local/bin/yomiyasu-run.py" run ...` takes the arguments of
`yomiyasu_check.py` and starts the one file `installed_plugins.json` names for
yomiyasu, the same file this hook asks to verify. It starts nothing else, and
neither rule is loosened: `claude-path` still refuses every other path with
`claude` in it, and this hook still refuses a body with no record.
`python3 scripts/yomiyasu-run.test.py` covers it with a stub yomiyasu.

## Replies the user reads

[`check-reply.py`](check-reply.py) is a `Stop` hook. It sends a reply back
once when it says 次のコマンド, 次の 1 行 or 次を打って and shows no code, and
when `language` in `settings.json` is Japanese and a reply of 200 characters
or more, code left out, is under 5% kana and kanji. The reason names the rule
that fired and the fix in one line.

`python claude/check-reply.test.py` passes the language in, so it reads no
settings file.
