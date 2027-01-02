#!/usr/bin/env python3
r"""Keep session records under a folder's new path after the folder is moved.

Run the script with the old and new folder paths. It performs a dry run by default. When no session can move, it prints the archived count when that count is above 0, then `nothing to move`, and stops. Otherwise, it prints the number of sessions that would move, the archived count when that count is above 0, a note naming running Codex processes with their ids when any are found, and the “not moved” list. It does not print session ids or paths. Add `--apply` to make changes. Use `--codex-home` to choose the Codex home. Use `--codex` with a command string or a JSON list such as `["C:\\Program Files\\x\\codex.exe"]`. Relative paths are taken from the working directory. A drive root supplied as NEW keeps its separator, such as `X:\`.

The script asks Codex through `codex app-server` and `thread/resume` to record each new path and edits no session file; because Codex resumes a subagent only through its parent, ancestors are resumed first, with no new directory for an ancestor that is not moving. Codex records a resumed subagent’s parent directory whatever directory is requested, so a subagent is resumed only when its parent’s post-move directory is the directory the subagent should have; otherwise it and everything below it is held, not resumed, and unchanged. With `--apply`, each held session that was due to move is listed on a failed line and the exit code is 1, while a held ancestor not due to move gets no line; the hold can be caused by an ancestor higher than the parent. Codex stores the working directory in several places and addresses rollout files by byte offset.

It refuses setup when it cannot obtain the list of running programs, the Codex version is not exactly `0.180.0`, the new folder is missing, the old folder still exists unless both names identify the same folder differing only in letter case on Windows, the state database cannot be read, the new folder's spelling does not match a name held by a parent folder's listing, Codex cannot be run, the Codex version check times out, or `--codex` is malformed. On Windows, it walks the new path from the root, listing each parent folder. It refuses with exit code 2, naming the spelling on disk, when a folder name differs from the listed name in letter case. The drive letter, server, and share are not checked. A name that the parent's listing does not hold, such as a short 8.3 alias, is passed over and the names below it are still checked. A junction or subst target is not followed beyond what its parent lists. A folder that cannot be listed ends the walk without a refusal. These refusals also apply to dry runs. With `--apply`, it additionally refuses when Codex or the desktop app is running, including a background server with no window, or when a backup cannot be made because of a file-system error. The running-program check matches only `codex`, `codex.exe`, and `chatgpt.exe` in the Windows and Linux listings; a macOS desktop app may not be recognised. If backup creation fails, the script tries to remove the unfinished backup folder. If it cannot remove it, it prints a warning naming the folder and leaves it in place; the `migrate-backups` parent then is not empty. A folder whose existence cannot be determined is treated as still there and warned about. Unexpected errors in the script's own work end with exit code 1 and an `error:` line. Sessions that did not move are listed on `failed:` lines. Ctrl+C is not handled specially.

When the Codex program started for the version check exceeds its time limit, the script stops waiting and tries to stop it and what it started. On Windows, a program that already exited while a child of it is still running may leave that child running.

Archived sessions are counted and skipped. Before applying changes, the script backs up `state_5.sqlite` and `thread_history_1.sqlite` when they exist, their `-wal` and `-shm` files, the rollouts of sessions to move, and the rollouts of the parents resumed for those sessions. Rollouts outside the Codex home are recorded under `rollouts-outside-the-home`, with an `outside-the-home.json` manifest. If Codex stores a rollout compressed, as a `.zst` file next to the recorded name, the backup preserves that stored file. A missing rollout is warned about and is not included in the backup.

Success is decided by what the state database says afterwards. Exit code 0 means that nothing was refused or failed: the command was a dry run, an applied move succeeded, there was nothing to move, Codex reported an error for a session but the state database shows the new path, or a rollout was missing from the backup. In the latter cases, a `note:` line or warning is printed; exit code 0 does not mean that no message was printed. Exit code 1 means something failed, including an unexpected error; read the output. Exit code 2 means the operation was refused or argparse reported an argument error.

After full success, a second run finds nothing to move. After a partial failure, a later run retries the remaining sessions and creates another backup.

The statements about real Codex behaviour come from Codex's source and runs against a throwaway home with Codex `0.180.0`; they do not come from this repository's tests, which use a stub.
"""
import argparse
import json
import os
import queue
import re
import shlex
import shutil
import sqlite3
import tempfile
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

VERIFIED_VERSION = '0.180.0'
CODEX_PROCESS_NAMES = {'codex', 'codex.exe', 'chatgpt.exe'}
REQUEST_TIMEOUT = 120
CLOSE_TIMEOUT = 30


def _key(path):
    """A path with the Windows prefix and backslashes normalised (only for Windows-style paths: a
    backslash is an ordinary character in a POSIX name)."""
    if _folds_case(path):
        if path.upper().startswith('\\\\?\\UNC\\'):
            path = '\\\\' + path[8:]
        elif path.startswith('\\\\?\\'):
            path = path[4:]
        path = path.replace('\\', '/')
    return path.rstrip('/')


def _folds_case(path):
    """Windows paths (a drive letter, `\\\\?\\` or a UNC name) are compared without regard to case."""
    return bool(re.match(r'^(\\\\|[A-Za-z]:)', path))


def remap(cwd, old, new):
    """Return `cwd` with the folder `old` replaced by `new`, or None if `cwd` is not under `old`.

    Codex stores a working directory as `\\\\?\\C:\\dir`, `C:\\dir` or `C:/dir`, so the
    comparison ignores the prefix, the slash style and the case, and matches whole
    path parts only: `old-two` is not under `old`.
    """
    stripped, wanted = _key(cwd), _key(old)
    fold = _folds_case(cwd) or _folds_case(old)
    a, b = (stripped.lower(), wanted.lower()) if fold else (stripped, wanted)
    if a == b:
        rest = ''
    elif a.startswith(b + '/'):
        rest = stripped[len(wanted):]
    else:
        return None
    joined = _key(new) + rest
    if joined == '' or re.fullmatch(r'[A-Za-z]:', joined):
        joined += '/'  # a root keeps its separator
    return joined.replace('/', '\\') if (_folds_case(cwd) or _folds_case(new)) else joined


def codex_command(text):
    """The command that starts Codex: a JSON list, or one program with arguments."""
    if text.startswith('['):
        words = json.loads(text)
        if not words or not all(isinstance(word, str) for word in words):
            raise ValueError('--codex as a list must hold the program and its arguments, as strings')
        return words
    return [word.strip('"') for word in shlex.split(text, posix=False)]


def run_limited(command, seconds, env):
    """Run a command and return its output; past `seconds` it is killed together with what it started
    (a wrapper's child would otherwise hold the pipe open and keep us waiting)."""
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, text=True,
                               errors='replace', start_new_session=(os.name != 'nt'))
    try:
        return process.communicate(timeout=seconds)[0]
    except subprocess.TimeoutExpired:
        kill_tree(process)
        try:
            process.communicate(timeout=5)  # a child that outlived its parent may still hold the pipe
        except subprocess.TimeoutExpired:
            pass
        raise


def kill_tree(process):
    """Kill a process and what it started."""
    if os.name == 'nt':
        subprocess.run(['taskkill', '/T', '/F', '/PID', str(process.pid)], capture_output=True)
    else:
        try:
            os.killpg(process.pid, 9)
        except OSError:
            pass
    if process.poll() is None:
        process.kill()


def codex_version(command):
    """The version `codex --version` prints, or None. It runs with a throwaway CODEX_HOME so that
    it leaves nothing in the real one."""
    with tempfile.TemporaryDirectory() as scratch:
        stdout = run_limited([*command, '--version'], 60, dict(os.environ, CODEX_HOME=scratch))
    lines = stdout.strip().splitlines()
    found = re.fullmatch(r'(?:codex-cli\s+)?(\d+\.\d+\.\d+)', lines[-1].strip()) if lines else None
    return found.group(1) if found else None


def running_codex_processes():
    """Names of running Codex programs (the CLI, its servers, the desktop app)."""
    if os.name == 'nt':
        done = subprocess.run(['tasklist', '/fo', 'csv', '/nh'], capture_output=True, text=True, errors='replace')
        text = done.stdout
        if done.returncode != 0 or not text.strip():
            raise OSError('tasklist gave no list of running programs')
        rows = [line.strip('"').split('","') for line in text.splitlines() if line.strip()]
        found = [(row[0], row[1] if len(row) > 1 else '?') for row in rows]
    else:
        done = subprocess.run(['ps', '-eo', 'comm,pid'], capture_output=True, text=True, errors='replace')
        text = done.stdout
        if done.returncode != 0 or not text.strip():
            raise OSError('ps gave no list of running programs')
        found = [(Path(parts[0]).name, parts[1]) for parts in (line.rsplit(None, 1) for line in text.splitlines()[1:])
                 if len(parts) == 2]
    return [f'{name} (pid {pid})' for name, pid in found if name.lower() in CODEX_PROCESS_NAMES]


def query_state(home, sql):
    """Rows of the state database. It is read from a copy, so a reader never creates or changes
    the `-wal` and `-shm` files next to the real one."""
    with tempfile.TemporaryDirectory() as scratch:
        for suffix in ('', '-wal'):
            source = Path(home) / ('state_5.sqlite' + suffix)
            if source.exists():
                shutil.copy2(source, Path(scratch) / source.name)
        db = sqlite3.connect(Path(scratch) / 'state_5.sqlite')
        try:
            return db.execute(sql).fetchall()
        finally:
            db.close()


def read_threads(home):
    """(id, cwd, rollout_path, archived) of every thread."""
    return query_state(home, 'select id, cwd, rollout_path, coalesce(archived, 0) from threads')


def read_parents(home):
    """{subagent thread id: parent thread id}."""
    if not query_state(home, "select 1 from sqlite_master where name = 'thread_spawn_edges'"):
        return {}
    return {child: parent for child, parent in
            query_state(home, 'select child_thread_id, parent_thread_id from thread_spawn_edges')}


def resume_order(thread_ids, parents):
    """The ids to resume, each after its ancestors, because Codex resumes a subagent only through
    its parent."""
    order = []
    for thread_id in thread_ids:
        chain = [thread_id]
        while parents.get(chain[-1]) and parents[chain[-1]] not in chain:
            chain.append(parents[chain[-1]])
        order += [each for each in reversed(chain) if each not in order]
    return order


def threads_to_move(home, old, new):
    """(movable, archived): for each thread under `old`, (id, cwd, new cwd, rollout path); the
    archived ones are listed apart because Codex will not resume them."""
    movable, archived = [], []
    for thread_id, cwd, rollout, is_archived in read_threads(home):
        target = remap(cwd, old, new)
        if target is not None and _key(cwd) != _key(target):  # already spelled as the new path: moved before
            (archived if is_archived else movable).append((thread_id, cwd, target, rollout))
    return movable, archived


def back_up(home, rollouts):
    """Copy the databases and the rollouts about to be touched; return the backup folder and
    the rollouts that could not be copied because the file is missing."""
    home = Path(home)
    stamp = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ')
    target, number = home / 'migrate-backups' / stamp, 1
    while target.exists():  # a second run within the same second
        number += 1
        target = home / 'migrate-backups' / f'{stamp}-{number}'
    target.mkdir(parents=True)
    try:
        return _copy_into(home, target, rollouts)
    except BaseException:
        shutil.rmtree(target, onerror=_make_writable_and_retry)  # a half backup must not look like a whole one
        if _still_there(target):
            print(f'warning: the unfinished backup folder could not be removed; delete it by hand: {target}', file=sys.stderr)
        raise


def _still_there(path):
    """True unless the system says the path is not there (a path that cannot be examined counts as there)."""
    try:
        os.lstat(path)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    return True


def _make_writable_and_retry(function, path, _error):
    try:
        os.chmod(path, 0o700)
        function(path)
    except (OSError, TypeError):
        pass


def _copy_into(home, target, rollouts):
    for name in ('state_5.sqlite', 'state_5.sqlite-wal', 'state_5.sqlite-shm',
                 'thread_history_1.sqlite', 'thread_history_1.sqlite-wal', 'thread_history_1.sqlite-shm'):
        if (home / name).exists():
            shutil.copy2(home / name, target / name)
    missing, outside = [], {}
    for index, rollout in enumerate(rollouts):
        plain = rollout.replace('/', '\\') if _folds_case(rollout) else rollout
        if plain.upper().startswith('\\\\?\\UNC\\'):
            plain = '\\\\' + plain[8:]
        elif plain.startswith('\\\\?\\'):
            plain = plain[4:]
        source = Path(plain) if plain and Path(plain).is_absolute() else home / plain
        stored = [path for path in (source, source.with_name(source.name + '.zst')) if path.is_file()] if plain else []
        if not stored:
            missing.append(rollout)
            continue
        for found in stored:
            try:
                relative = found.resolve().relative_to(home.resolve())
            except ValueError:
                relative = Path('rollouts-outside-the-home') / str(index) / found.name
                outside[relative.as_posix()] = str(found)
            (target / relative).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(found, target / relative)
    if outside:  # where each copy under rollouts-outside-the-home came from, for putting it back
        (target / 'outside-the-home.json').write_text(json.dumps(outside, indent=2), encoding='utf-8')
    return target, missing


class AppServer:
    """`codex app-server` over stdio, speaking the JSON-RPC lines Codex uses."""

    def __init__(self, command, home):
        env = dict(os.environ, CODEX_HOME=str(home))
        self.process = subprocess.Popen([*command, 'app-server'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.DEVNULL, env=env, text=True, encoding='utf-8', errors='replace',
                                        start_new_session=(os.name != 'nt'))
        self.lines = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()
        self.counter = 0

    def _read(self):
        try:
            for line in self.process.stdout:
                if line.strip():
                    try:
                        message = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(message, dict):
                        self.lines.put(message)
        finally:
            self.lines.put(None)

    def request(self, method, params):
        self.counter += 1
        self.process.stdin.write(json.dumps({'id': self.counter, 'method': method, 'params': params}) + '\n')
        self.process.stdin.flush()
        deadline = time.monotonic() + REQUEST_TIMEOUT
        while True:
            left = deadline - time.monotonic()  # a server that keeps sending other messages still runs out
            if left <= 0:
                raise TimeoutError(f'{method} did not answer in {REQUEST_TIMEOUT} s')
            try:
                message = self.lines.get(timeout=left)
            except queue.Empty:
                raise TimeoutError(f'{method} did not answer in {REQUEST_TIMEOUT} s')
            if message is None:
                raise RuntimeError(f'codex app-server ended before answering {method}')
            if message.get('id') == self.counter and 'method' not in message:
                if 'error' in message:
                    error = message['error']
                    raise RuntimeError(error.get('message', 'error') if isinstance(error, dict) else str(error))
                return message.get('result')

    def start(self):
        self.request('initialize', {'clientInfo': {'name': 'codex-migrate-project', 'version': '1'},
                                    'capabilities': {'experimentalApi': True}})
        self.process.stdin.write('{"method":"initialized"}\n')
        self.process.stdin.flush()

    def close(self):
        """End the server; a server that does not end is killed with whatever it started."""
        try:
            self.process.stdin.close()
            self.process.wait(CLOSE_TIMEOUT)
        except Exception:
            pass
        kill_tree(self.process)


def _as_spelled_on_disk(path):
    """The path with each folder name below the root spelled as its parent lists it, or None when the
    given spelling is already right. A part the listing does not hold (a short 8.3 alias) is passed through."""
    drive, rest = os.path.splitdrive(path)
    parts = [part for part in rest.replace('/', '\\').split('\\') if part]
    current, changed = drive + '\\', False
    for part in parts:
        try:
            names = os.listdir(current)
        except OSError:
            return None
        if part in names:
            current = os.path.join(current, part)
            continue
        same = [name for name in names if name.lower() == part.lower()]
        if not same:  # a name the listing does not hold, such as a short 8.3 alias: go on below it
            current = os.path.join(current, part)
            continue
        if len(same) != 1:
            return None
        current, changed = os.path.join(current, same[0]), True
    return current if changed else None


def same_folder(a, b, exact=False):
    """True when two stored forms name one folder. The case is ignored for Windows paths unless
    `exact` (a rename that only changes the case); the real path is compared when the spelling differs."""
    fold = (lambda s: s) if exact or not (_folds_case(a) or _folds_case(b)) else str.lower
    if fold(_key(a)) == fold(_key(b)):
        return True
    if exact:
        return False  # a rename in case only: the spelling is the whole question
    return fold(_key(os.path.realpath(_key(a)))) == fold(_key(os.path.realpath(_key(b))))


def not_resumable(order, parents, folders, exact=False):
    """The subagents in `order` that must not be resumed: Codex gives a subagent its parent's folder,
    so one is left alone when that is not the folder it should have, and so is all below it.
    `folders` holds the folder each thread should have afterwards."""
    held = set()
    for thread_id in order:
        parent = parents.get(thread_id)
        if parent and (parent in held or not folders.get(parent) or not folders.get(thread_id)
                       or not same_folder(folders[parent], folders[thread_id], exact=exact)):
            held.add(thread_id)
    return held


NOT_MOVED = '''Not moved:
- Lists that Codex builds by scanning the session files (the default `thread/list`, `exec resume`,
  and the picker when the state database cannot answer) still show the old path until the session
  has a new turn. The picker and `resume --last` read the state database first, which is updated.
- Subagents that could not be resumed, and everything under them, were not moved.
- Archived sessions under the old path stay where they were (Codex refuses to resume them);
  unarchive them with `codex unarchive`, then run this again.
- The desktop app's own state (its project list and catalog) keeps the old path.
- Trust: Codex asks again whether to trust the new folder, and a project's own hooks need trusting again.
- Paths inside the conversation text, tool output and history stay as they were.
- A compressed rollout is replaced by a plain one next to it (Codex does this); the backup keeps the original.'''


def _main(argv, list_processes=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('old', help='the folder as it was named')
    parser.add_argument('new', help='the folder as it is named now (it must exist; the old one must not)')
    parser.add_argument('--apply', action='store_true', help='write; without it nothing changes')
    parser.add_argument('--codex-home', default=os.environ.get('CODEX_HOME') or str(Path.home() / '.codex'))
    parser.add_argument('--codex', default='codex', help='the command that starts Codex')
    args = parser.parse_args(argv)

    def refuse(text):
        print(f'refused: {text}', file=sys.stderr)
        return 2

    home = Path(args.codex_home)
    old, new = os.path.abspath(args.old), os.path.abspath(args.new)
    if not (home / 'state_5.sqlite').is_file():
        return refuse(f'no state_5.sqlite in {home}')
    if not Path(new).is_dir():
        return refuse(f'the new folder does not exist: {new}')
    case_only = (_folds_case(old) and _key(old).lower() == _key(new).lower() and _key(old) != _key(new)
                 and Path(old).exists() and os.path.samefile(old, new))  # one folder, renamed in case
    shown = _as_spelled_on_disk(new) if _folds_case(new) else None
    if shown is not None:
        return refuse(f'spell the new folder as it is on disk, because Codex stores the spelling it is given: {shown}')
    if Path(old).exists() and not case_only:
        return refuse(f'the old folder still exists, so it has not been moved: {old}')
    try:
        command = codex_command(args.codex)
        version = codex_version(command)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        return refuse(f'cannot run Codex ({args.codex}): {error}')
    if version != VERIFIED_VERSION:
        return refuse(f'this was checked against Codex {VERIFIED_VERSION}, found {version}; '
                      f're-check the storage layout before changing the version in this script')
    try:
        running = (list_processes or running_codex_processes)()
    except (OSError, subprocess.SubprocessError) as error:
        return refuse(f'cannot tell whether Codex is running: {error}')
    if running and args.apply:
        return refuse(f'close Codex and the desktop app first, including a background server with no window '
                      f'({", ".join(sorted(set(running)))}); this script closes nothing')
    try:
        movable, archived = threads_to_move(home, old, new)
        targets = {row[0]: row[2] for row in movable}
        parents = read_parents(home)
        order = resume_order(targets, parents)
        threads = read_threads(home)
        rollouts = {row[0]: row[2] for row in threads}
        folders = {**{row[0]: row[1] for row in threads}, **targets}
        held = not_resumable(order, parents, folders, exact=case_only)
    except (sqlite3.Error, OSError) as error:
        return refuse(f'cannot read the sessions in {home / "state_5.sqlite"}: {error}')
    if archived:
        print(f'{len(archived)} archived sessions under the old path will not move (unarchive them first)')
    if not movable:
        print('nothing to move')
        return 0
    if not args.apply:
        print(f'{len(movable)} sessions under the old path would move')
        stuck = len(held & set(targets))
        if stuck:
            print(f"note: {stuck} of them are subagents that cannot move because their parent’s post-move directory is not the directory they should have.")
        print('dry run: nothing was changed; add --apply to move them')
        if running:
            print(f'note: Codex is running ({", ".join(sorted(set(running)))}); close it before --apply')
        print(NOT_MOVED)
        return 0
    print(f'moving {len(movable)} sessions')
    try:
        backup, missing = back_up(home, [rollouts[thread_id] for thread_id in order if thread_id in rollouts])
    except OSError as error:
        return refuse(f'cannot make the backup, so nothing was changed: {error}')
    print(f'backup: {backup}')
    for rollout in missing:
        print(f'warning: not in the backup, the file is missing: {rollout}', file=sys.stderr)
    problems = {thread_id: "A required ancestor’s post-move directory is not the directory this session should have, so the session was held and left unchanged." for thread_id in held}
    server = None
    try:
        server = AppServer(command, home)
        server.start()
        for thread_id in order:
            if thread_id in held:
                continue
            target = targets.get(thread_id)  # None: an ancestor, resumed as it is
            try:
                server.request('thread/resume', {'threadId': thread_id, **({'cwd': target} if target else {})})
            except TimeoutError as error:
                problems[thread_id] = str(error)
                break  # the server is stuck: do not wait out every remaining session
            except Exception as error:
                problems[thread_id] = str(error)
    except Exception as error:
        problems['codex app-server'] = str(error)
    finally:
        if server:
            server.close()
    failed = []
    done_ids = {row[0] for row in movable}
    try:
        now = {row[0]: row[1] for row in read_threads(home)}
    except (sqlite3.Error, OSError) as error:
        now = None
        failed.append(('the database', f'cannot be read after the run: {error}'))
    for thread_id, _, target, _ in movable:
        if now is None:
            failed.append((thread_id, 'not known: the database cannot be read'))
        elif thread_id not in now:
            failed.append((thread_id, 'the session is no longer in the database'))
        elif not same_folder(now[thread_id], target, exact=case_only):
            failed.append((thread_id, problems.get(thread_id) or problems.get('codex app-server')
                           or f'the database still says {now[thread_id]}'))
    for thread_id, why in failed:
        print(f'failed: {thread_id}: {why}', file=sys.stderr)
    if failed:
        print(f'{len([f for f in failed if f[0] in done_ids])} of {len(movable)} sessions did not move. '
              f'The backup above holds the originals.', file=sys.stderr)
        return 1
    for thread_id, why in problems.items():
        print(f'note: {thread_id}: Codex reported "{why}" but the database has the new path', file=sys.stderr)
    print(f'moved {len(movable)} sessions')
    print(NOT_MOVED)
    return 0


def main(argv, list_processes=None):
    """Run the move; exit code 0 moved or nothing to move, 1 something failed, 2 refused."""
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, 'reconfigure'):
            stream.reconfigure(errors='replace')  # a path the console cannot show must not end the run
    try:
        return _main(argv, list_processes)
    except SystemExit:
        raise
    except Exception as error:
        print(f'error: {type(error).__name__}: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
