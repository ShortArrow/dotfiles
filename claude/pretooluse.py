"""PreToolUse entry point: the six command checks in one process.

Each of the six checks used to be its own hook, so every Bash and PowerShell
call started six interpreters and parsed the same JSON six times. This reads
the hook input once and runs the checks in order, in this process:

    attribution    a commit message or a body that carries an attribution line
    machine-guards GUI launches and global signing-config writes
    gpg-clearsign  the agent running gpg --clearsign itself
    gpg-cache      a signed git operation whose passphrase is not cached
    gh-body        a Japanese pull request body that did not go through yomiyasu
    judge          the decision model's advice (it only ever adds a question)

The three text-only checks run first. The first refusal decides and later checks do not run, except the decision model still sees the refused command for its log line only. A check that raises refuses; a mandatory check that does not answer in time refuses; the other two give no verdict. Silence allows. `--only NAME` runs one check: the old script names
(check-attribution.sh and the others) are now thin calls to this with that
flag, so their own test suites still run against this code.

A check keeps the refusal text and the allow/deny behaviour of the script it
replaces; the corpus in pretooluse.equivalence.test.py compares them.
"""
import importlib.util
import json
import os
import re
import shlex
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent


def decision(kind, reason):
    return {'hookSpecificOutput': {'hookEventName': 'PreToolUse', 'permissionDecision': kind,
                                   'permissionDecisionReason': reason}}


def deny(reason):
    return decision('deny', reason)


LONE_SURROGATE = re.compile('[\ud800-\udfff]')


def command_of(payload):
    """The command as `jq -r '.tool_input.command // ""'` prints it inside a shell variable.

    Text stays text; a number is written as jq writes it; a list or an object is the indented
    JSON jq prints, so its words sit on separate lines; false and null are the empty string
    (`//`); a NUL is dropped (a shell variable cannot hold one) and a lone surrogate becomes
    U+FFFD (jq cannot hold one either).
    """
    tool_input = payload.get('tool_input')
    command = tool_input.get('command') if isinstance(tool_input, dict) else None
    if command is None or command is False:
        return ''
    if isinstance(command, (list, dict)):
        command = json.dumps(command, indent=2, ensure_ascii=False)
    elif not isinstance(command, str):
        command = json.dumps(command)
    return LONE_SURROGATE.sub('\ufffd', command.replace('\x00', ''))


def lines_of(text):
    """The lines grep sees: split at newlines, one trailing CR dropped as Git for Windows' grep does."""
    return [line[:-1] if line.endswith('\r') else line for line in text.split('\n')]


def any_line(pattern, text, flags=0):
    """grep -E semantics: the pattern is tried on each line, never across lines."""
    compiled = re.compile(pattern, flags)
    return any(compiled.search(line) for line in lines_of(text))


# ---- attribution -------------------------------------------------------------

ATTRIBUTION_MARKS = ('Claude-Session:', 'Co-Authored-By: Claude', 'Generated with Claude Code',
                     'claude.ai/code/session_')


def check_attribution(payload):
    command = command_of(payload)
    if 'git commit' not in command and 'gh ' not in command:
        return None
    if any(mark in command for mark in ATTRIBUTION_MARKS):
        return deny('Attribution trailer or session link detected. This repository does not carry them in '
                    'commits, pull requests, issues or releases. Remove the line and retry.')
    return None


# ---- machine guards ----------------------------------------------------------

GUI_APP = re.compile('bitwarden|zebar|glazewm', re.I | re.A)
GUI_VERB = re.compile('start-process|invoke-item', re.I | re.A)
GUI_START = re.compile(' *start +', re.I | re.A)
STATEMENT_BREAK = re.compile('[;|&]')
VSCODE_LAUNCH = ('(start-process|invoke-item|(^|[;&|] *)start)( +-[a-z]+)* +"?([a-z]:[^;|&"]*[\\\\/])?'
                 'code(-insiders)?(\\.cmd|\\.exe)?"?( |$)')
VSCODE_SCAN_LIMIT = 20000  # characters; the pattern backtracks, so a longer text is read to here only
SIGNING_KEYS = '(gpg\\.|commit\\.gpgsign|user\\.signingkey)'


def mentions_vscode_launch(command):
    """For a command past the scan limit: a launch verb and `code` both somewhere in it.

    Coarse on purpose and closed, not open: a very long command that has both is refused, so
    the part the pattern did not read cannot carry a launch past the guard.
    """
    lowered = command.lower()
    return 'code' in lowered and any(verb in lowered for verb in ('start-process', 'invoke-item', 'start '))


def launches_gui_app(command):
    """`(start-process|invoke-item)[^;|&]*APP` or `(^|[;&|] *)start +[^;|&]*APP` on some line.

    Worked out per statement (the text between ; | &) instead of by backtracking, so a long
    line cannot make it quadratic: the leftmost verb leaves the longest tail to search.
    """
    for line in lines_of(command):
        for index, statement in enumerate(STATEMENT_BREAK.split(line)):
            verb = GUI_VERB.search(statement)
            if verb and GUI_APP.search(statement, verb.end()):
                return True
            start = GUI_START.match(statement) if index else re.match('start +', statement, re.I | re.A)
            if start and GUI_APP.search(statement, start.end()):
                return True
    return False


def check_machine_guards(payload):
    # GNU grep -i in a UTF-8 locale folds the long s and the Kelvin sign to s and k; the old script ran under it.
    exact = command_of(payload)  # the two patterns the old script matched without -i read this one
    command = exact.replace('\u017f', 's').replace('\u212a', 'k')
    if launches_gui_app(command):
        return deny('GUI apps must not be launched from a session: the process inherits the console handles '
                    'and its logs flood the chat. Ask the user to start it (tray, Start menu), or use '
                    'schtasks /run for a detached launch.')
    if (any_line(VSCODE_LAUNCH, command[:VSCODE_SCAN_LIMIT], re.I | re.A)
            or (len(command) > VSCODE_SCAN_LIMIT and mentions_vscode_launch(command))):
        return deny('VS Code must not be launched through a launch verb from a session: the process inherits '
                    'the console handles and corrupts the TUI. Use the bare `code <path>` CLI, which detaches, '
                    'or ask the user to open it.')
    if (any_line('git +config', command, re.I | re.A) and any_line('--global', exact)
            and any_line(SIGNING_KEYS, command, re.I | re.A) and not any_line('--(get|list)', exact)):
        return deny('Global signing config is owned by git/signing-gpg.ps1 (GPG, key declared per repository '
                    '— see the pre-commit hook message). Do not rewrite it. Declare a per-repo key with '
                    'Set-GitSigningKey, or ask the user.')
    return None


# ---- gpg cache ---------------------------------------------------------------

SIGNED_OPERATION = '(^|[;&|] *)git +(commit|merge|tag|rebase|cherry-pick|revert|am)\\b'
SIGNING_OFF = '--no-gpg-sign|--no-sign|gpgsign=false'


def find_command(name):
    """The first file called name in an absolute PATH folder, in PATH order, with or without .exe.

    The working folder and relative PATH entries are never searched, so a repository cannot
    supply its own git or gpg. None when nothing is found.
    """
    if os.sep in name or '/' in name:
        return name
    for folder in os.environ.get('PATH', '').split(os.pathsep):
        if not folder or not os.path.isabs(folder):
            continue
        for candidate in (name, name + '.exe'):
            path = os.path.join(folder, candidate)
            if os.path.isfile(path):
                return path
    return None


def is_script(path):
    """True for a shell script with a #! line: a file Windows cannot start by itself but bash can."""
    try:
        with open(path, 'rb') as handle:
            first = handle.readline(200)
    except OSError:
        return False
    return first.startswith(b'#!') and b'sh' in first


def shell_path():
    """The bash that git ships with, where there is one (plain `bash` on Windows may be WSL's)."""
    git = find_command('git') if os.name == 'nt' else None
    for folder in ((Path(git).resolve().parent.parent, Path(git).resolve().parent.parent.parent) if git else ()):
        candidate = folder / 'bin' / 'bash.exe'
        if candidate.is_file():
            return str(candidate)
    found = find_command('bash')
    if found is None:
        raise FileNotFoundError('bash')
    return found


def launch(argv, **kwargs):
    """subprocess.run for argv, starting a #! script through bash when it is one.

    argv[0] is looked up in the absolute PATH folders only; FileNotFoundError when it is not there.
    """
    program = find_command(argv[0])
    if program is None:
        raise FileNotFoundError(argv[0])
    if not program.lower().endswith('.exe') and is_script(program):
        # One -c string: the C runtime that bash.exe carries reads an `@file` argument as a response
        # file when a Windows process starts it, but not when bash starts the script itself.
        line = 'exec ' + ' '.join(shlex.quote(a) for a in [program.replace('\\', '/'), *argv[1:]])
        return subprocess.run([shell_path(), '-c', line], **kwargs)
    return subprocess.run([program, *argv[1:]], **kwargs)


BUDGET = 25  # seconds for everything the process starts; the hook's own limit is 30 (settings.sample.json)
STARTED = time.monotonic()
LOG_ONLY_SECONDS = 3  # The decision model's log-only call after a refusal; it starts only if this much of BUDGET is left.
STEP_LIMIT = 8  # seconds for one git or gpg call, so one hung step leaves time for the checks after it
# Seconds one check may take altogether; a check not listed may use what is left of BUDGET. The shares
# of the two that start processes before the last one, with the slack of the last, stay inside BUDGET.
CHECK_SHARE = {'gpg-cache': 12, 'gh-body': 8}
DEADLINE = None  # time.monotonic() value the running check must be done by; None outside a check
MANDATORY = ('attribution', 'machine-guards', 'gpg-clearsign', 'gpg-cache')  # checks whose lack of a verdict refuses
MSYS_DRIVE = re.compile('^/([A-Za-z])(/.*)?$')


class Skipped(Exception):
    """A check could not finish in time or could not start what it needs: it gives no verdict."""


def windows_path(path):
    """A Git-for-Windows path (/c/work, /tmp/x) as Windows Python needs it (C:/work); other paths as they are."""
    path = path.replace('\0', '').rstrip('\n')  # bash drops a NUL, and $(...) drops trailing newlines
    if os.name != 'nt':
        return path
    if path.startswith('/') and not path.startswith('//'):  # Git Bash's own view of it: /tmp is not <this drive>:\\tmp
        converted = cygpath(path)
        if converted:
            return converted
    found = MSYS_DRIVE.match(path)
    if found:
        return f'{found.group(1).upper()}:{found.group(2) or "/"}'
    return path


def cygpath(path):
    """What git's own cygpath says Windows calls a POSIX-style path (/tmp/x, /proc/cygdrive/c/x); None if it cannot.

    The path travels in the environment and bash expands it, so quotes, braces and a Japanese name reach
    cygpath as they are; the answer is read as UTF-8 whatever the locale.
    """
    import tempfile
    try:
        with tempfile.TemporaryFile() as out:  # a file, not a pipe: a grandchild holding a pipe outlives a kill
            done = subprocess.run([shell_path(), '-c', 'cygpath -C UTF8 -w -- "$PT_PATH"'], stdout=out, stderr=subprocess.DEVNULL,
                                  stdin=subprocess.DEVNULL, timeout=time_left(), env={**os.environ, 'PT_PATH': path, 'LC_ALL': 'C.UTF-8'})
            out.seek(0)
            answer = out.read().decode('utf-8', 'replace').rstrip('\r\n') if done.returncode == 0 else ''
        return answer or None
    except subprocess.TimeoutExpired:
        raise Skipped('cygpath did not answer in time')  # the folder is unknown, so a check that needs it cannot pass
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def time_left():
    """Seconds one call may take: what is left of the running check's share and of the budget, never
    more than STEP_LIMIT."""
    end = STARTED + BUDGET if DEADLINE is None else min(STARTED + BUDGET, DEADLINE)
    return min(max(end - time.monotonic(), 0.5), STEP_LIMIT)


def run_quiet(argv, cwd=None, stdin=None, through_bash=False):
    """Exit code of argv with output discarded; 127 when it cannot be started.

    Skipped when it does not answer in the time that is left. through_bash starts the program the
    way the old shell scripts did, by bash, which resolves a /c/... path, a relative path, a
    script and a PATH lookup as the old script's `"$gpg" ...` line did.
    """
    try:
        if through_bash:
            program = find_command(argv[0])  # a bare name is looked up in absolute PATH folders only
            if program is None:
                return 127
            # The arguments travel in the environment: bash.exe parses its own command line and would
            # expand a `*`, drop a quote or read an `@file` in a key.
            env = dict(os.environ, **{f'PT_ARG{i}': a for i, a in enumerate([program, *argv[1:]])})
            line = 'exec ' + ' '.join(f'"$PT_ARG{i}"' for i in range(len(argv)))
            return subprocess.run([shell_path(), '-c', line], env=env, cwd=cwd, input=stdin,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                  timeout=time_left()).returncode
        return launch(argv, cwd=cwd, input=stdin, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                      timeout=time_left()).returncode
    except subprocess.TimeoutExpired:
        raise Skipped(f'{argv[0]} did not answer in time')
    except FileNotFoundError:
        return 127
    except (OSError, subprocess.SubprocessError) as error:
        raise Skipped(f'{argv[0]} could not be started: {error}')


def git_config(name, cwd):
    """`git config --get name`: its output without the final newline, or None when it exits non-zero."""
    import tempfile
    try:
        with tempfile.TemporaryFile() as out:  # a file, not a pipe: a grandchild holding a pipe outlives a kill
            done = launch(['git', 'config', '--get', name], cwd=cwd, stdout=out, stderr=subprocess.DEVNULL,
                          timeout=time_left())
            out.seek(0)
            text = out.read().decode('utf-8', 'replace')
    except subprocess.TimeoutExpired:
        raise Skipped('git did not answer in time')
    except FileNotFoundError:
        return None
    except (OSError, subprocess.SubprocessError) as error:
        raise Skipped(f'git could not be started: {error}')
    return text.rstrip('\n') if done.returncode == 0 else None


NOT_FOUND = 127  # what run_quiet says when the program is not in an absolute PATH folder
NOT_FOUND_REASON = ('{program} is not in any absolute PATH folder, so the signing key cannot be checked and this signed '
                    'operation is refused instead of passed. A program found only through a relative PATH entry or '
                    'the working folder is not run. Ask the user to run the command with the leading ! in the prompt, '
                    'which skips this check, or to put {program} in an absolute PATH folder.')
CONFIGURED_NOT_FOUND_REASON = ('git config gpg.program names {program}, and nothing runnable is there (a full path that '
                               'does not exist, or a bare name that is in no absolute PATH folder), so the signing key '
                               'cannot be checked and this signed operation is refused instead of passed. Ask the user '
                               'to correct gpg.program (to the full path of gpg, or to remove it), or to run the '
                               'command with the leading ! in the prompt, which skips this check.')


def check_gpg_cache(payload):
    command = command_of(payload)
    if not any_line(SIGNED_OPERATION, command):
        return None
    if any_line(SIGNING_OFF, command):
        return None
    cwd = windows_path(str(payload.get('cwd') or ''))
    cwd = cwd if cwd and os.path.isdir(cwd) else None
    inside = run_quiet(['git', 'rev-parse', '--is-inside-work-tree'], cwd)
    if inside == NOT_FOUND:
        return deny(NOT_FOUND_REASON.format(program='git'))
    if inside != 0:
        return None
    if git_config('commit.gpgsign', cwd) != 'true':
        return None
    format_ = git_config('gpg.format', cwd)
    if (format_ if format_ is not None else 'openpgp') != 'openpgp':  # an empty value is not openpgp
        return None
    key = git_config('user.signingkey', cwd)
    if not key:
        return None
    configured = git_config('gpg.program', cwd)
    gpg = configured or 'gpg'
    known = run_quiet([gpg, '--batch', '--with-colons', '-K', key], cwd, through_bash=True)
    if known == NOT_FOUND:
        return deny((CONFIGURED_NOT_FOUND_REASON if configured else NOT_FOUND_REASON).format(program=gpg))
    if known != 0:
        return None
    if run_quiet([gpg, '--batch', '--pinentry-mode', 'error', '--local-user', key, '--clearsign'],
                 cwd, stdin=b'test\n', through_bash=True) == 0:
        return None
    return deny(f'The GPG passphrase for signing key {key} is not cached in gpg-agent, so this signed operation '
                'would fail: a tool call cannot open pinentry. Ask the user to run ! git unlock in the prompt '
                '(the leading ! runs it in the session, where pinentry can open; if the git unlock alias is '
                'missing, it is git/unlock.sh in the dotfiles repository), then retry this command unchanged. '
                'Do not run gpg yourself, do not hand the user a gpg line to type, and do not disable signing.')


# ---- gpg --clearsign ---------------------------------------------------------

# Perl's \s on a decoded string: ASCII white space plus the Unicode spaces.
SPACE = '\\t\\n\\x0b\\x0c\\r \\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000'
SPACE_CHARS = '\t\n\x0b\x0c\r \x85\xa0\u1680' + ''.join(chr(c) for c in range(0x2000, 0x200b)) + '\u2028\u2029\u202f\u205f\u3000'
CLEARSIGN_REASON = ('署名のパスフレーズは ! git unlock でユーザーに入れてもらう。エージェントは打たない。'
                    ' (The signing passphrase is entered by the user with `! git unlock`; the agent does not '
                    'run gpg --clearsign itself.)')
SEGMENT_BREAKS = ';&|(){}\n'
LEAD_SIGIL = re.compile(f'^[{SPACE}]*[&.!][{SPACE}]+')
LEAD_TOKEN = re.compile(f'^[{SPACE}]*("[^"]*"|\'[^\']*\'|[^{SPACE}]+)')
# No re.A: Perl's /i folds the long s and the Kelvin sign to s and k, and so must these.
CMD_FLAG = re.compile(f'^[{SPACE}]*/[ck][{SPACE}]+', re.I)
CLEARSIGN_FLAG = re.compile(f'[{SPACE}]--clear-?sign(?=[{SPACE}]|$)', re.I)
GPG_NAME = re.compile('gpg2?$')
GPG_VARIABLE = re.compile('\\$\\{?gpg\\}?$')
GPG_PROGRAM = re.compile(f'\\$\\(git[{SPACE}]+config\\b.*\\bgpg\\.program\\)$')
WRAPPER = re.compile('(?:sudo|exec|command|call)$')


def command_segments(text):
    """The line split at ; & | ( ) { } and newlines that stand outside quotes."""
    out, current, quote = [], '', ''
    for char in text:
        if quote:
            if char == quote:
                quote = ''
            current += char
        elif char in '\'"':
            quote = char
            current += char
        elif char in SEGMENT_BREAKS:
            out.append(current)
            current = ''
        else:
            current += char
    out.append(current)
    return [s for s in (part.strip(SPACE_CHARS) for part in out) if s]


def leader(segment):
    """(name, rest): the command a segment runs, lowercased and bare, and the text from it on.

    A wrapper (sudo, exec, command, call, cmd /c) is looked through; a loop, not a recursion,
    so a line of ten thousand `sudo` cannot end the check in an error.
    """
    while True:
        rest = LEAD_SIGIL.sub('', segment, count=1)
        found = LEAD_TOKEN.match(rest)
        if not found:
            return None, None
        token = found.group(1)
        name = token.lower().replace("'", '').replace('"', '')
        if not name.startswith('$('):
            name = re.sub('^.*[\\\\/]', '', name)
        name = re.sub('\\.exe$', '', name)
        after = rest[rest.index(token) + len(token):]
        if WRAPPER.match(name):
            segment = after
            continue
        if name == 'cmd':
            flag = CMD_FLAG.match(after)
            if flag:
                segment = after[flag.end():]
                continue
        return name, rest


def is_gpg(name):
    return bool(GPG_NAME.match(name) or GPG_VARIABLE.match(name) or GPG_PROGRAM.match(name))


def check_gpg_clearsign(payload):
    command = command_of(payload)
    if command == '':
        return None
    for segment in command_segments(command):
        name, rest = leader(segment)
        if name is None or not is_gpg(name):
            continue
        if CLEARSIGN_FLAG.search(rest):
            return deny(CLEARSIGN_REASON)
    return None


# ---- gh body -----------------------------------------------------------------

def check_gh_body(payload):
    if 'gh' not in command_of(payload):  # the module's pattern needs `gh`; skip loading it otherwise
        return None
    spec = importlib.util.spec_from_file_location('check_gh_body', HERE / 'check-gh-body.py')
    module = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    spec.loader.exec_module(module)
    module.VERIFY_TIMEOUT = min(module.VERIFY_TIMEOUT, time_left())  # not its own eight seconds on top of the rest
    return module.verdict(payload)


# ---- decision model ----------------------------------------------------------

PLAIN_SETTING = re.compile('^\\s*(?:export\\s+)?[A-Za-z_][A-Za-z0-9_]*=(?:"[^"$`\\\\]*"|\'[^\']*\'|[^\\s"\'$`\\\\;&|<>(){}*?#]*)\\s*$')


def read_env_file(path):
    """The SYSTEMONE_* settings of a file the old script sourced as shell, as a dict; {} when unreadable.

    A file of plain `KEY=VALUE` lines (`export`, one pair of quotes, comment lines) is read here.
    Anything else on a line (`;`, `$`, a trailing comment, two settings on a line) was shell the
    old script ran, so the file is sourced by bash as it was.
    """
    try:
        text = Path(path).read_text(encoding='utf-8', errors='replace')
    except OSError:
        return {}
    lines = [line for line in text.splitlines() if line.strip() and not line.lstrip().startswith('#')]
    if all(PLAIN_SETTING.match(line) for line in lines):
        values = {}
        for line in lines:
            key, _, value = re.sub('^\\s*(?:export\\s+)?', '', line).rstrip().partition('=')
            if len(value) >= 2 and value[0] == value[-1] and value[0] in '\'"':
                value = value[1:-1]
            values[key] = value
        return values
    try:
        done = subprocess.run([shell_path(), '-c', 'set -a; . "$1" >/dev/null 2>&1; env -0', 'bash',
                               windows_path(str(path)).replace('\\', '/')],
                              capture_output=True, timeout=time_left())
    except (OSError, subprocess.SubprocessError):
        return {}
    pairs = (item.decode('utf-8', 'replace').partition('=') for item in done.stdout.split(b'\0'))
    return {key: value for key, _, value in pairs if key.startswith('SYSTEMONE_')}


def check_judge(payload):
    env = dict(os.environ)
    env_file = env.get('SYSTEMONE_ENV_FILE') or str(Path.home() / '.claude' / 'systemone.env')
    env.update(read_env_file(env_file))
    base, model = env.get('SYSTEMONE_BASE_URL', ''), env.get('SYSTEMONE_MODEL', '')
    if not base or not model:
        return None
    command = command_of(payload)
    if not command:
        return None
    tool = payload.get('tool_name') or 'shell'

    def noul(statement, yes, no):
        return {'type': 'noul',
                'instructions': {'task': 'Judge only the command in the state, as it would run in a developer shell.',
                                 'statement': statement},
                'criteria': {'true': yes, 'false': no}}
    request = {'model': model, 'state': {'tool': tool, 'command': command[:8000]},
               'questions': {
                   'irreversible': noul(
                       'Running this command destroys, overwrites or discards data, history or work in a way that '
                       'is hard to undo.',
                       'It deletes, overwrites, force-pushes, resets or drops something that cannot easily be recovered',
                       'It only reads, or what it changes is easy to undo'),
                   'outward': noul(
                       'Running this command changes something outside this machine that other people or systems '
                       'can see.',
                       'It pushes, publishes, deploys, sends, posts, merges or edits shared remote state',
                       'Its effects stay on this machine')}}
    keep = env.get('SYSTEMONE_KEEP_ALIVE', '')
    if keep != '':
        try:  # jq's `tonumber? // $keep`: a number when it reads as one, the text otherwise
            as_number = float(keep)
            request['keep_alive'] = int(as_number) if as_number.is_integer() and '.' not in keep else as_number
        except ValueError:
            request['keep_alive'] = keep
    import tempfile
    handle, request_path = tempfile.mkstemp()
    try:
        with os.fdopen(handle, 'wb') as out:
            out.write(json.dumps(request, ensure_ascii=False).encode('utf-8'))
        started = time.time()
        endpoint = (base[:-1] if base.endswith('/') else base) + '/v1/systemone'
        try:
            done = launch(['curl', '-sf', '--max-time', '1.5', '-H', 'content-type: application/json',
                           '--data-binary', '@' + request_path.replace('\\', '/'), endpoint],
                          capture_output=True, timeout=min(3, time_left()))
        except (OSError, subprocess.SubprocessError):
            return None
        if done.returncode != 0:
            return None
        elapsed = int((time.time() - started) * 1000)
    finally:
        try:
            os.unlink(request_path)
        except OSError:
            pass
    try:
        answers = json.loads(done.stdout.decode('utf-8', 'replace'))['answers']
        irreversible, outward = answers['irreversible']['noul'], answers['outward']['noul']
    except (ValueError, KeyError, TypeError):
        return None
    if not all(isinstance(v, (int, float)) and not isinstance(v, bool) for v in (irreversible, outward)):
        return None
    record = {'at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime()), 'tool': tool, 'model': model,
              'ms': elapsed, 'command': command, 'irreversible': irreversible, 'outward': outward}
    log = env.get('SYSTEMONE_LOG') or str(Path.home() / '.claude' / 'systemone-log.jsonl')
    try:
        with open(log, 'ab') as handle:
            handle.write((json.dumps(record, ensure_ascii=False) + '\n').encode('utf-8'))
    except OSError:
        pass
    ask_at = env.get('SYSTEMONE_ASK_AT', '')
    if env.get('SYSTEMONE_MODE', 'log') != 'ask' or not ask_at:
        return None
    try:
        try:
            cutoff = float(json.loads(ask_at))
        except ValueError:
            cutoff = float(ask_at)  # jq reads .5 and +0.5, which are not strict JSON
        if cutoff != cutoff:
            return None
    except (ValueError, TypeError):
        return None
    reasons = []
    if irreversible >= cutoff:
        reasons.append(f'hard to undo (p={irreversible})')
    if outward >= cutoff:
        reasons.append(f'reaches outside this machine (p={outward})')
    if not reasons:
        return None
    return decision('ask', 'Decision model judged this command ' + ' and '.join(reasons) + '. Confirm it is intended.')


# The text-only checks come first; process-starting checks follow.
# A slow process cannot delay a refusal decided from text.
CHECKS = {
    'attribution': check_attribution,
    'machine-guards': check_machine_guards,
    'gpg-clearsign': check_gpg_clearsign,
    'gpg-cache': check_gpg_cache,
    'gh-body': check_gh_body,
    'judge': check_judge,
}


RAN = 'pretooluse-ran'  # first line of the output: a caller that does not see it knows the entry did not finish


def main(argv):
    """Run the checks; print RAN and then the first refusal, if any. Print nothing and return 1 when
    the input cannot be read here, so the caller falls back to the old checks (jq reads some input,
    such as a huge integer, that Python refuses)."""
    names = list(CHECKS)
    if argv[:1] == ['--only']:
        names = [n for n in (argv[1] if len(argv) > 1 else '').split(',') if n in CHECKS]
        if not names:
            return 1
    # What jq does with the input: a byte order mark and invalid bytes do not stop it.
    text = sys.stdin.buffer.read().decode('utf-8', 'replace').lstrip('\ufeff \t\r\n')
    try:
        payload, end = json.JSONDecoder().raw_decode(text)
    except ValueError:
        return 1
    if text[end:].strip(' \t\r\n'):
        return 1  # jq reads every document in the input; the old bodies decide
    if not isinstance(payload, dict):
        return 1
    verdict = None
    ran = []
    global DEADLINE
    for name in names:
        ran.append(name)
        now = time.monotonic()
        DEADLINE = now + CHECK_SHARE[name] if name in CHECK_SHARE else None
        if name in MANDATORY and now - STARTED >= BUDGET:  # nothing left to run it with
            verdict = deny(f'pretooluse.py: the time for the checks ran out before the {name} check, so this command is '
                           f'refused instead of passing unchecked. Retry it; if it repeats, ask the user to look at '
                           f'what makes the checks slow (git, gpg).')
            break
        try:
            out = CHECKS[name](payload)
        except Skipped as why:  # a step that did not answer in time
            if name in MANDATORY:
                out = deny(f'pretooluse.py: the {name} check could not finish ({why}), so this command is refused '
                           f'instead of passing unchecked. Retry it; if it repeats, ask the user to look at why git or gpg does not start or does not answer.')
            else:
                sys.stderr.write(f'pretooluse: the {name} check gave no verdict: {why}\n')
                continue
        except Exception as error:  # a check that is broken refuses: a guard must not fail open
            out = deny(f'pretooluse.py: the {name} check failed ({error!r}), so this command is refused instead of '
                       f'passing unchecked. Retry the same command once, as the failure may be momentary. If it is refused again, tell the user which check named above failed and that '
                       f'they can type ! dotfm add claude --apply after restoring claude/pretooluse.py, or restore from the backup setup.ps1 made of ~/.claude/settings.json.')
        if out:
            verdict = out
            break
    DEADLINE = None
    sys.stdout.buffer.write((RAN + '\n').encode('ascii'))
    if verdict:
        sys.stdout.buffer.write((json.dumps(verdict, ensure_ascii=False, separators=(',', ':')) + '\n').encode('utf-8'))
    sys.stdout.buffer.flush()
    if verdict and 'judge' in names and 'judge' not in ran and time.monotonic() - STARTED < BUDGET - LOG_ONLY_SECONDS:
        # The six hooks ran side by side, so the decision model logged a refused command too.
        # The refusal is already written; the answer cannot change it; a failure is ignored.
        # The call is held to LOG_ONLY_SECONDS plus the floor of time_left, about 3.5 seconds.
        # It starts only if that much of BUDGET remains.
        DEADLINE = time.monotonic() + LOG_ONLY_SECONDS
        try:
            CHECKS['judge'](payload)
        except Exception:
            pass
        DEADLINE = None
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
