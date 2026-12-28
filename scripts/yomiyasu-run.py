"""Run yomiyasu_check.py of the installed yomiyasu plugin from a folder that is not named for claude.

Usage: python "$HOME/.local/bin/yomiyasu-run.py" run --stdin ...   (any arguments of yomiyasu_check.py)

yomiyasu's script lives under ~/.claude/plugins, and attack-guard's `claude-path`
rule refuses an agent that runs a script from a folder whose name contains
`claude`. check-gh-body.py still wants a record that only `yomiyasu_check.py
run` writes. This file is the command an agent can type for that run: it sits
where dotfm links it (~/.local/bin), and it starts the one file
installed_plugins.json names for yomiyasu, which is the file check-gh-body.py
asks to verify, so the record's tool hashes match.

It is not a way to run other scripts. The arguments go to yomiyasu_check.py as
its arguments; the program started is always the file found the way
check-gh-body.py finds it (the same lookup and first match, except that an entry
with no installPath, or one that is not a list of objects, is skipped here), and only when
that file, with '..' and links resolved, sits under <config>/plugins.

What this does not bound, the same as for the hook's own verify call:
- <config> is CLAUDE_CONFIG_DIR when it is set, and ~/.claude otherwise, where
  the home folder comes from HOME or USERPROFILE. A caller that sets either
  runs its own file, and a caller's PYTHONPATH and other Python variables reach
  the child. An agent can already run its own file from a folder not named for
  claude; this adds no reach.
- Whoever can write in the folder this file sits in (~/.local/bin) can plant a
  module that Python loads first.
- Whoever can write inside <config>/plugins (a copy, a hard link to a file
  elsewhere, an edited installed_plugins.json) decides what runs.
- A yomiyasu of any marketplace name is taken, and every subcommand of
  yomiyasu_check.py is passed through, not only `run`.

yomiyasu's own state folder, working directory, standard input and exit code
are left as they are.
"""
import json
import os
import subprocess
import sys
from pathlib import Path


def yomiyasu_check_script():
    """yomiyasu_check.py of the installed yomiyasu plugin, or None. Same lookup as check-gh-body.py."""
    config = os.environ.get('CLAUDE_CONFIG_DIR') or Path.home() / '.claude'
    try:
        plugins = json.loads(Path(config, 'plugins', 'installed_plugins.json').read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    registered = plugins.get('plugins') if isinstance(plugins, dict) else None
    for name, installs in (registered.items() if isinstance(registered, dict) else ()):
        if name.split('@')[0] != 'yomiyasu' or not isinstance(installs, list):
            continue
        for install in installs:
            if not isinstance(install, dict) or not install.get('installPath'):
                continue
            for scripts in ('skills/yomiyasu/scripts', 'scripts'):
                script = Path(str(install.get('installPath') or ''), scripts, 'yomiyasu_check.py')
                if script.is_file():
                    return script
    return None


def inside_plugin_folder(resolved):
    """Whether resolved, a path whose '..' and links are already resolved, sits under <config>/plugins."""
    config = os.environ.get('CLAUDE_CONFIG_DIR') or Path.home() / '.claude'
    return Path(config, 'plugins').resolve() in resolved.parents


def main(argv):
    script = yomiyasu_check_script()
    if script is None:
        sys.stderr.write('yomiyasu-run: yomiyasu_check.py was not found; '
                         'installed_plugins.json names no installed yomiyasu plugin.\n')
        return 2
    # Resolved once: the path that is checked is the path that is started.
    real = script.resolve()
    if not inside_plugin_folder(real):
        sys.stderr.write(f'yomiyasu-run: {script} is outside the plugin folder; not run.\n')
        return 2
    return subprocess.run([sys.executable, str(real), *argv]).returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
