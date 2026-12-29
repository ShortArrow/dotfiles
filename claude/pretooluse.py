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

The three that only read the command text come first; the three that start a
process follow. The first check that refuses decides; later checks do not run.
A check that raises is skipped and reported on stderr, and the rest still run. Silence is the
allow verdict, as before. `--only NAME` runs one check: the old script names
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


def command_of(payload):
    command = (payload.get('tool_input') or {}).get('command')
    return '' if command is None else (command if isinstance(command, str) else str(command))


def any_line(pattern, text, flags=0):
    """grep -E semantics: the pattern is tried on each line, never across lines."""
    compiled = re.compile(pattern, flags)
    return any(compiled.search(line) for line in text.split('\n'))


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

GUI_APPS = '(bitwarden|zebar|glazewm)'
GUI_LAUNCH = (f'(start-process|invoke-item)[^;|&]*{GUI_APPS}', f'(^|[;&|] *)start +[^;|&]*{GUI_APPS}')
VSCODE_LAUNCH = ('(start-process|invoke-item|(^|[;&|] *)start)( +-[a-z]+)* +"?([a-z]:[^;|&"]*[\\\\/])?'
                 'code(-insiders)?(\\.cmd|\\.exe)?"?( |$)')
SIGNING_KEYS = '(gpg\\.|commit\\.gpgsign|user\\.signingkey)'


def check_machine_guards(payload):
    command = command_of(payload)
    if any(any_line(p, command, re.I) for p in GUI_LAUNCH):
        return deny('GUI apps must not be launched from a session: the process inherits the console handles '
                    'and its logs flood the chat. Ask the user to start it (tray, Start menu), or use '
                    'schtasks /run for a detached launch.')
    if any_line(VSCODE_LAUNCH, command, re.I):
        return deny('VS Code must not be launched through a launch verb from a session: the process inherits '
                    'the console handles and corrupts the TUI. Use the bare `code <path>` CLI, which detaches, '
                    'or ask the user to open it.')
    if (any_line('git +config', command, re.I) and any_line('--global', command)
            and any_line(SIGNING_KEYS, command, re.I) and not any_line('--(get|list)', command)):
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


CALL_TIMEOUT = 3  # seconds for one git or gpg call; the hook as a whole has ten


def run_quiet(argv, cwd=None, stdin=None):
    """Exit code of argv with output discarded, or 127 when it cannot be started or does not answer."""
    try:
        return launch(argv, cwd=cwd, input=stdin, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                      timeout=CALL_TIMEOUT).returncode
    except (OSError, subprocess.SubprocessError):
        return 127


def git_config(name, cwd):
    """`git config --get name` as the shell's command substitution gives it: stripped, '' on failure."""
    try:
        done = launch(['git', 'config', '--get', name], cwd=cwd, capture_output=True, timeout=CALL_TIMEOUT)
    except (OSError, subprocess.SubprocessError):
        return ''
    return done.stdout.decode('utf-8', 'replace').rstrip('\n') if done.returncode == 0 else ''


def check_gpg_cache(payload):
    command = command_of(payload)
    if not any_line(SIGNED_OPERATION, command):
        return None
    if any_line(SIGNING_OFF, command):
        return None
    cwd = payload.get('cwd') or ''
    cwd = cwd if cwd and os.path.isdir(cwd) else None
    if run_quiet(['git', 'rev-parse', '--is-inside-work-tree'], cwd) != 0:
        return None
    if git_config('commit.gpgsign', cwd) != 'true':
        return None
    if (git_config('gpg.format', cwd) or 'openpgp') != 'openpgp':
        return None
    key = git_config('user.signingkey', cwd)
    if not key:
        return None
    gpg = git_config('gpg.program', cwd) or 'gpg'
    if run_quiet([gpg, '--batch', '--with-colons', '-K', key], cwd) != 0:
        return None
    if run_quiet([gpg, '--batch', '--pinentry-mode', 'error', '--local-user', key, '--clearsign'],
                 cwd, stdin=b'test\n') == 0:
        return None
    return deny(f'The GPG passphrase for signing key {key} is not cached in gpg-agent, so this signed operation '
                'would fail: a tool call cannot open pinentry. Ask the user to run ! git unlock in the prompt '
                '(the leading ! runs it in the session, where pinentry can open; if the git unlock alias is '
                'missing, it is git/unlock.sh in the dotfiles repository), then retry this command unchanged. '
                'Do not run gpg yourself, do not hand the user a gpg line to type, and do not disable signing.')


# ---- gpg --clearsign ---------------------------------------------------------

# Perl's \s on a decoded string: ASCII white space plus the Unicode spaces.
SPACE = '\\t\\n\\x0b\\x0c\\r \\x85\\xa0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000'
CLEARSIGN_REASON = ('署名のパスフレーズは ! git unlock でユーザーに入れてもらう。エージェントは打たない。'
                    ' (The signing passphrase is entered by the user with `! git unlock`; the agent does not '
                    'run gpg --clearsign itself.)')
SEGMENT_BREAKS = ';&|(){}\n'
STRIP_SPACE = re.compile(f'^[{SPACE}]+|[{SPACE}]+$')
HAS_NON_SPACE = re.compile(f'[^{SPACE}]')
LEAD_SIGIL = re.compile(f'^[{SPACE}]*[&.!][{SPACE}]+')
LEAD_TOKEN = re.compile(f'^[{SPACE}]*("[^"]*"|\'[^\']*\'|[^{SPACE}]+)')
CMD_FLAG = re.compile(f'^[{SPACE}]*/[ck][{SPACE}]+', re.I)
CLEARSIGN_FLAG = re.compile(f'[{SPACE}]--clear-?sign(?=[{SPACE}]|\\Z)', re.I)
GPG_NAME = re.compile('gpg2?\\Z')
GPG_VARIABLE = re.compile('\\$\\{?gpg\\}?\\Z')
GPG_PROGRAM = re.compile(f'\\$\\(git[{SPACE}]+config\\b.*\\bgpg\\.program\\)\\Z')
WRAPPER = re.compile('(?:sudo|exec|command|call)\\Z')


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
    return [s for s in (STRIP_SPACE.sub('', part) for part in out) if HAS_NON_SPACE.search(s)]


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
        name = re.sub('\\.exe\\Z', '', name)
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
    return module.verdict(payload)


# ---- decision model ----------------------------------------------------------

def read_env_file(path):
    """KEY=VALUE lines of a settings file, `export` and one pair of quotes allowed; {} when unreadable."""
    try:
        text = Path(path).read_text(encoding='utf-8')
    except OSError:
        return {}
    values = {}
    for line in text.splitlines():
        found = re.match('^\\s*(?:export\\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*?)\\s*$', line)
        if not found or line.lstrip().startswith('#'):
            continue
        value = found.group(2)
        if len(value) >= 2 and value[0] == value[-1] and value[0] in '\'"':
            value = value[1:-1]
        values[found.group(1)] = value
    return values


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
                          capture_output=True, timeout=3)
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
        answers = json.loads(done.stdout.decode('utf-8'))['answers']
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
        cutoff = float(json.loads(ask_at))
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


# The checks that only read the command text come first; those that start a process
# (git, gpg, yomiyasu, curl) follow, so a slow or failing one cannot hold up a refusal.
CHECKS = {
    'attribution': check_attribution,
    'machine-guards': check_machine_guards,
    'gpg-clearsign': check_gpg_clearsign,
    'gpg-cache': check_gpg_cache,
    'gh-body': check_gh_body,
    'judge': check_judge,
}


def main(argv):
    names = list(CHECKS)
    if argv[:1] == ['--only']:
        names = [n for n in (argv[1] if len(argv) > 1 else '').split(',') if n in CHECKS]
    try:
        payload = json.loads(sys.stdin.buffer.read().decode('utf-8'))
    except ValueError:
        return 0
    if not isinstance(payload, dict):
        return 0
    for name in names:
        try:
            out = CHECKS[name](payload)
        except Exception as error:  # one check failing must not skip the ones after it
            sys.stderr.write(f'pretooluse: the {name} check failed and was skipped: {error!r}\n')
            continue
        if out:
            sys.stdout.buffer.write((json.dumps(out, ensure_ascii=False, separators=(',', ':')) + '\n').encode('utf-8'))
            break
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
