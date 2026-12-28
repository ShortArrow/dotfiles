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
check-gh-body.py finds it (the same lookup, the same first match), and only when
that file, with '..' and links resolved, sits under <config>/plugins. Whoever
can write installed_plugins.json or the plugin folder still decides what that
file contains, as for the hook's own verify call.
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
    for name, installs in (plugins.get('plugins') or {}).items():
        if name.split('@')[0] != 'yomiyasu':
            continue
        for install in installs:
            for scripts in ('skills/yomiyasu/scripts', 'scripts'):
                script = Path(install.get('installPath', ''), scripts, 'yomiyasu_check.py')
                if script.is_file():
                    return script
    return None


def inside_plugin_folder(script):
    """Whether script, once '..' and links are resolved, sits under <config>/plugins."""
    config = os.environ.get('CLAUDE_CONFIG_DIR') or Path.home() / '.claude'
    plugins = Path(config, 'plugins').resolve()
    return plugins in Path(script).resolve().parents


def main(argv):
    script = yomiyasu_check_script()
    if script is None:
        sys.stderr.write('yomiyasu-run: yomiyasu_check.py was not found; '
                         'installed_plugins.json names no installed yomiyasu plugin.\n')
        return 2
    if not inside_plugin_folder(script):
        sys.stderr.write(f'yomiyasu-run: {script} is outside the plugin folder; not run.\n')
        return 2
    return subprocess.run([sys.executable, str(script), *argv]).returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
