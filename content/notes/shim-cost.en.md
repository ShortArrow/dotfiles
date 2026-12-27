---
title: "Why mise tools are launched through symlinks instead of shims"
description: "A mise shim starts three processes for one command and stays between the terminal and the tool until the tool exits. On 2026-12-27 bat --version took a median of 215 ms through its shim and 17 ms through a symlink to the real executable, and bat and zi did not return the prompt. A directory of symlinks to the real executables avoids both problems."
summary: "Why mise-managed tools are launched through symlinks here, which 88 of 182 shims still use their shim, and how to measure the figures again."
---

Two mise-managed tools stopped working normally on this machine. `bat`
printed the file, but the prompt did not come back afterwards. `zi`, the
interactive mode of zoxide, changed the directory but printed nothing and
also did not return the prompt. In both cases Ctrl-C brought the shell back.
Running the same executables directly, without going through mise, worked
fine, so the problem was in how the tools were launched.

## What a shim does

`mise\shims\bat.exe` is not bat itself. It is a small program that starts
mise, asks mise which version of bat applies to the current directory, and
then starts that bat. One command therefore creates three processes: the
shim, mise, and the tool.

That matters here because [this machine](/machine/) runs centrally managed
endpoint protection, and every new process is scanned before it runs. I ran
`bat --version` fifteen times through each path, after one uncounted run,
with the output discarded:

| launched through | median | range over 15 runs |
|---|---|---|
| the shim | 215 ms | 205–304 ms |
| a symlink to the executable | 17 ms | 16–21 ms |
| `cmd /c exit`, starting cmd.exe and exiting | 39 ms | 37–41 ms |

Measured on 2026-12-27 with mise 2026.7.13, pwsh 7.6.11 and Windows build
26300, by `windows/Measure-ShimCost.ps1`. A second run of the same script gave
medians of 229 ms through the shim and 16 ms through the symlink.

The shim path takes about 200 ms longer than the symlink. It starts two
more processes, the shim and mise, and mise does its own work to resolve the
version. I did not separate the time the endpoint protection spends scanning
from the time mise spends resolving, so the table does not say how the 200 ms
divides between them.

## Why the prompt did not come back

Slowness alone would not explain a prompt that never returns. The second
problem is that the shim does not exit after starting the tool. It stays
running until the tool finishes, so for the whole run there is an extra
console process between the terminal and the tool.

The two tools that broke are the two that talk to the terminal directly.
`bat` pipes its output into `less` for paging, and `zi` prints the chosen
directory to standard output so that the shell function around it can `cd`
there. Both assume that the other end of their standard streams is the
terminal. With the shim in between, that assumption fails, and each of them
waits for something that never arrives.

## Why not `mise activate`

mise's own answer to this is `mise activate`, which does the version
resolution in the shell instead of in a shim. A hook runs before every
prompt and rewrites `PATH` so that the tools for the current directory come
first. Nothing sits between the terminal and the tool.

The hook, `mise hook-env`, is itself a process, so it gets the same scan. It
took a median of 202 ms (181–484 ms over 15 runs, output discarded), at every
prompt, even when the next command has nothing to do with mise. It also makes
`PATH` long. In a fresh `pwsh -NoProfile` started from this repository's
folder, `PATH` was 3,534 characters, and 7,640 after one `mise hook-env`.
cmd.exe stops resolving commands once `PATH` is longer than 8,191
characters, which leaves 551. The length after the hook depends on the folder
it runs in and on the tools mise has installed. The remaining room is needed
for other things, which is covered in [the PATH budget](/notes/path-budget/).

Measured on 2026-12-27 with mise 2026.7.13, pwsh 7.6.11 and Windows build
26300, by `windows/Measure-ShimCost.ps1`.

## The symlink directory

What I use instead is a directory, `%LocalAppData%\mise\bin`, containing one
entry per tool that points at the tool's real executable. Launching a tool
through it creates one process, it adds a single short entry to `PATH`, and
no hook runs at the prompt.

`windows/Sync-MiseBinFarm.ps1` builds the directory by going through the
shims directory and looking up each shim's executable in the bin paths that
`mise bin-paths` lists. On 2026-12-27
(mise 2026.7.13) the shims directory held 182 shims, and the rule in that
script divides them like this:

| outcome | shims |
|---|---|
| a symlink to the executable | 85 |
| a one-line `.cmd` wrapper | 9 |
| kept on the shim, by name | 41 |
| kept on the shim, because a DLL sits beside the executable | 37 |
| kept on the shim, because mise resolves nothing | 10 |

Counted by `windows/Measure-ShimCost.ps1` from this repository's folder,
with the sync script's own functions and exclusion list. Which executable a
link points at follows the mise configuration of the folder it is counted
from, so a version pinned here can differ from the one a sync run elsewhere
links. This is what the rule produces, not what the
farm on disk holds: a farm last synced under an older rule differs by the
entries that rule has since moved back to their shims.

The 88 tools that keep their shim are slower and work as before:

- 41 are skipped by name. Python locates its standard library relative to
  its own executable, so started through a symlink it would look inside the
  symlink directory and not find it. The rust tools are skipped because
  `~/.cargo/bin` is already on `PATH`.
- 37 are skipped because the executable has a DLL beside it. Started through
  a symlink, Windows looks for the DLLs in the symlink directory, where there
  are none. 36 of the 37 are the JDK's tools, and the other is openocd; the
  JDK's `java.exe` stops at a dialog saying `jli.dll` was not found.
- 10 are skipped because mise no longer resolves them to anything.

A tool whose entry point is a batch file, such as the `.cmd` that npm
installs for a package, gets a one-line `.cmd` wrapper that runs it with
every argument. A symlink named `.exe` that points at a batch file is
refused by the loader, and leaving such a tool on its shim makes mise launch
it under a `PATH` holding every install directory, which cmd.exe drops once
`PATH` passes 8,191 characters. The wrapper is the 9 entries in the table.

## Keeping the links valid

A symlink points at one fixed path, and `mise up` changes that path when it
installs a new version: node moves from `tools\node\22.14.0` to `22.15.0`,
and the link to the old directory stops working. So the symlink directory is
the one part of this setup that needs maintenance, and four things take care
of it:

- mise's postinstall hook runs the sync script after every install.
- The PowerShell profile runs the sync script in the background when it
  starts and finds a link whose target is gone.
- `windows/doctor.ps1` reports how many links currently point at a missing
  target.
- `pathlint/pathlint.toml` requires the linked tools to resolve from the
  symlink directory, not from the shims. A tool without a link falls back
  to its shim, so an upgrade can make a tool slow again but never makes it
  disappear.

## Measuring again

`windows/Measure-ShimCost.ps1` prints every figure on this page. It writes
nothing and prints no path from the user profile, and it begins with the
date and the mise, pwsh and Windows versions the figures belong to. Run it
with the machine otherwise idle, because another job's load shows in the
maximum first. `-Part Counts` prints only the division of the shims, which
needs no quiet machine.
The tool timed must be in both the shims and the symlink directory, and is
`bat` unless `-Tool` names another.
