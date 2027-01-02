"""Moving a project folder keeps its Codex sessions listed under the new path.

Run: python3 scripts/codex-migrate-project.test.py

Codex finds a session by its working directory, which it stores in several
places and addresses rollout files by byte offset, so the script does not edit
those files. It asks Codex itself (`codex app-server`, request `thread/resume`
with a new `cwd`) to record the new path, once Codex is closed.

These tests build a throwaway CODEX_HOME with the tables the script reads and a
stub `codex` that answers the three requests the script sends. Nothing here
touches a real Codex home, and every path is a made-up one.
"""
import hashlib
import importlib.util
import io
import json
import os
import shutil
import sqlite3
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('codex_migrate_project', HERE / 'codex-migrate-project.py')
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

STUB = textwrap.dedent('''\
    import json, os, sqlite3, sys
    if '--version' in sys.argv:
        print('codex-cli ' + os.environ.get('STUB_VERSION', '0.180.0'))
        sys.exit(0)
    home = os.environ['CODEX_HOME']
    log = open(os.path.join(home, 'stub-requests.log'), 'a')
    loaded = set()

    def parent_of(thread):
        db = sqlite3.connect(os.path.join(home, 'state_5.sqlite'))
        try:
            row = db.execute('select parent_thread_id from thread_spawn_edges where child_thread_id = ?', (thread,)).fetchone()
        except sqlite3.OperationalError:
            row = None
        db.close()
        return row and row[0]
    for line in sys.stdin:
        if not line.strip():
            continue
        message = json.loads(line)
        if 'id' not in message:
            continue
        method, params = message['method'], message.get('params') or {}
        log.write(method + '\\n'); log.flush()
        if os.environ.get('STUB_DIE') and method == 'initialize':
            sys.exit(3)
        if os.environ.get('STUB_FLOOD') and method == 'thread/resume':
            import time
            while True:
                print(json.dumps({'method': 'notice', 'params': {}}), flush=True)
                time.sleep(0.01)
        if method == 'initialize':
            result = {'codexHome': home}
        elif method == 'thread/resume':
            db = sqlite3.connect(os.path.join(home, 'state_5.sqlite'))
            row = db.execute('select rollout_path from threads where id = ?', (params['threadId'],)).fetchone()
            if os.environ.get('STUB_FAIL_ON') == params['threadId']:
                print(json.dumps({'id': message['id'], 'error': {'message': 'cannot resume'}}), flush=True)
                continue
            if parent_of(params['threadId']) not in (None, *loaded):  # the real Codex resumes a subagent only through its parent
                print(json.dumps({'id': message['id'], 'error': {'message': 'resume the parent first'}}), flush=True)
                continue
            loaded.add(params['threadId'])
            if parent_of(params['threadId']):  # the real Codex gives a subagent its parent's folder, whatever is asked
                inherited = db.execute('select cwd from threads where id = ?', (parent_of(params['threadId']),)).fetchone()[0]
                params = dict(params, cwd=inherited)
            if 'cwd' not in params:
                db.close()
                print(json.dumps({'id': message['id'], 'result': {}}), flush=True)
                continue
            if os.environ.get('STUB_HANG') == params['threadId']:
                import time; time.sleep(60)
            if os.environ.get('STUB_NOOP') == params['threadId']:
                print(json.dumps({'id': message['id'], 'result': {'cwd': params['cwd']}}), flush=True)
                continue
            if os.environ.get('STUB_VANISH') == params['threadId']:
                db.execute('delete from threads where id = ?', (params['threadId'],))
                db.commit()
                print(json.dumps({'id': message['id'], 'result': {}}), flush=True)
                continue
            if os.environ.get('STUB_ERROR_AFTER_WRITE') == params['threadId']:
                db.execute('update threads set cwd = ? where id = ?', (params['cwd'], params['threadId']))
                db.commit()
                print(json.dumps({'id': message['id'], 'error': {'message': 'late error'}}), flush=True)
                continue
            db.execute('update threads set cwd = ? where id = ?', (params['cwd'], params['threadId']))
            db.commit(); db.close()
            path = row[0]
            if path.endswith('.zst'):  # the real Codex writes a plain file in its place and points the row at it
                os.remove(path)
                path = path[:-len('.zst')]
                db = sqlite3.connect(os.path.join(home, 'state_5.sqlite'))
                db.execute('update threads set rollout_path = ? where id = ?', (path, params['threadId']))
                db.commit(); db.close()
            with open(path, 'a', encoding='utf8') as rollout:
                rollout.write(json.dumps({'type': 'event_msg', 'payload': {'type': 'thread_settings_applied', 'cwd': params['cwd']}}) + '\\n')
            result = {'cwd': params['cwd']}
        else:
            print(json.dumps({'id': message['id'], 'error': {'message': 'unknown ' + method}}), flush=True)
            continue
        print(json.dumps({'id': message['id'], 'result': result}), flush=True)
''')

IDS = {'archived': 'aaaaaaaa-0000-0000-0000-000000000006', 'inside': 'aaaaaaaa-0000-0000-0000-000000000001', 'sub': 'aaaaaaaa-0000-0000-0000-000000000002',
       'zst': 'aaaaaaaa-0000-0000-0000-000000000003', 'other': 'aaaaaaaa-0000-0000-0000-000000000004',
       'lookalike': 'aaaaaaaa-0000-0000-0000-000000000005'}


def digest_tree(root):
    out = {}
    for path in sorted(Path(root).rglob('*')):
        if path.is_file() and path.name != 'stub-requests.log':
            out[str(path.relative_to(root))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return out


class Fixture(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp())
        self.addCleanup(__import__('shutil').rmtree, self.base, True)
        self.home = self.base / 'codex-home'
        self.old = str(self.base / 'work' / 'old-name')
        self.new = str(self.base / 'work' / 'new-name')
        os.makedirs(self.new)  # the folder was moved; only the new path exists
        (self.home / 'sessions').mkdir(parents=True)
        self.stub = self.base / 'stub-codex.py'
        self.stub.write_text(STUB)
        self.command = [sys.executable, str(self.stub)]
        self.make_state()

    def rollout(self, name, compressed=False):
        path = self.home / 'sessions' / (name + ('.jsonl.zst' if compressed else '.jsonl'))
        path.write_bytes(b'\x28\xb5\x2f\xfd fake zstd bytes' if compressed else
                         json.dumps({'type': 'session_meta', 'payload': {'cwd': 'x'}}).encode() + b'\n')
        return str(path)

    def make_state(self):
        db = sqlite3.connect(self.home / 'state_5.sqlite')
        db.execute('create table threads (id text primary key, rollout_path text not null, cwd text not null, archived integer not null default 0)')
        for key, cwd in (('archived', self.old), ('inside', self.old), ('sub', self.old + os.sep + 'src'), ('zst', self.old),
                         ('other', str(self.base / 'work' / 'elsewhere')), ('lookalike', self.old + '-two')):
            db.execute('insert into threads values (?, ?, ?, ?)', (IDS[key], self.rollout(key, key == 'zst'), cwd, int(key == 'archived')))
        db.commit()
        db.close()
        (self.home / 'thread_history_1.sqlite').write_bytes(b'history stands in here')

    def cwds(self):
        db = sqlite3.connect(self.home / 'state_5.sqlite')
        rows = dict(db.execute('select id, cwd from threads'))
        db.close()
        return {key: rows[IDS[key]] for key in IDS}

    def run_tool(self, *extra, processes=(), env=None, old=None, new=None):
        argv = ['--codex-home', str(self.home), '--codex', json.dumps(self.command), *extra, old or self.old, new or self.new]
        out, err = io.StringIO(), io.StringIO()
        saved = dict(os.environ)
        os.environ.update(env or {})
        try:
            with redirect_stdout(out), redirect_stderr(err):
                code = tool.main(argv, list_processes=lambda: list(processes))
        finally:
            os.environ.clear()
            os.environ.update(saved)
        return code, out.getvalue(), err.getvalue()


class Remapping(unittest.TestCase):
    def test_a_posix_name_holding_a_backslash_stays_posix(self):
        self.assertEqual(tool.remap('/w/old/a\\\\b', '/w/old', '/w/new'), '/w/new/a\\\\b')

    def test_a_version_is_the_whole_output_not_a_piece_of_it(self):
        real = tool.run_limited
        try:
            tool.run_limited = lambda *a, **k: 'x0.180.0\n'
            self.assertIsNone(tool.codex_version(['codex']))
            tool.run_limited = lambda *a, **k: 'codex-cli 0.180.0\n'
            self.assertEqual(tool.codex_version(['codex']), '0.180.0')
        finally:
            tool.run_limited = real


    def test_a_posix_path_differing_in_case_is_another_folder(self):
        self.assertIsNone(tool.remap('/w/Old', '/w/old', '/w/new'))

    def test_the_old_path_and_what_is_under_it_move_and_lookalikes_do_not(self):
        remap = tool.remap
        self.assertEqual(remap('/w/old', '/w/old', '/w/new'), '/w/new')
        self.assertEqual(remap('/w/old/src/a', '/w/old', '/w/new'), '/w/new/src/a')
        self.assertIsNone(remap('/w/old-two', '/w/old', '/w/new'))
        self.assertIsNone(remap('/w/elsewhere', '/w/old', '/w/new'))

    def test_the_forms_codex_stores_on_windows_match_in_any_case(self):
        remap = tool.remap
        self.assertEqual(remap('\\\\?\\C:\\W\\Old\\src', 'c:/w/old', 'C:/w/new'), 'C:\\w\\new\\src')
        self.assertEqual(remap('C:/w/old', 'C:\\W\\OLD', 'C:\\w\\new'), 'C:\\w\\new')
        self.assertIsNone(remap('C:\\w\\older', 'C:\\w\\old', 'C:\\w\\new'))


class Parsing(unittest.TestCase):
    def test_a_unc_path_in_its_extended_form_is_the_same_path(self):
        self.assertEqual(tool.remap('\\\\?\\UNC\\srv\\sh\\old\\s', '\\\\srv\\sh\\old', '\\\\srv\\sh\\new'),
                         '\\\\srv\\sh\\new\\s')
        self.assertEqual(tool.remap('\\\\srv\\sh\\old', '\\\\?\\UNC\\srv\\sh\\old', '\\\\srv\\sh\\new'),
                         '\\\\srv\\sh\\new')

    def test_the_help_example_for_a_json_list_is_valid_json(self):
        import re
        example = re.search(r'(\[".*?\])', tool.__doc__).group(1)
        self.assertEqual(json.loads(example)[0].count('\\'), 3)  # the doubled backslashes read back as single ones

    def test_a_listing_line_without_a_name_is_skipped(self):
        class Done:
            returncode, stdout = 0, 'COMM PID\n 12\ncodex 40\n'
        real_run, real_name = tool.subprocess.run, tool.os.name
        tool.subprocess.run = lambda *a, **k: Done()
        tool.os.name = 'posix'
        try:
            self.assertEqual(tool.running_codex_processes(), ['codex (pid 40)'])
        finally:
            tool.subprocess.run, tool.os.name = real_run, real_name


class Guards(Fixture):
    def test_a_dry_run_changes_nothing_and_says_what_it_would_move(self):
        before = digest_tree(self.home)
        code, out, _ = self.run_tool()
        self.assertEqual(code, 0)
        self.assertEqual(digest_tree(self.home), before)
        self.assertIn('3 sessions', out)
        self.assertIn('dry run', out)
        self.assertFalse((self.home / 'stub-requests.log').exists())

    def test_it_refuses_while_codex_runs(self):
        code, _, err = self.run_tool('--apply', processes=['codex.exe app-server'])
        self.assertEqual(code, 2)
        self.assertIn('close', err)
        self.assertEqual(self.cwds()['inside'], self.old)

    def test_it_refuses_a_version_it_was_not_checked_with(self):
        code, _, err = self.run_tool('--apply', env={'STUB_VERSION': '0.181.0'})
        self.assertEqual(code, 2)
        self.assertIn('0.180.0', err)
        self.assertEqual(self.cwds()['inside'], self.old)

    def test_it_refuses_when_the_new_folder_is_missing_or_the_old_one_still_exists(self):
        os.rmdir(self.new)
        self.assertEqual(self.run_tool('--apply')[0], 2)
        os.makedirs(self.new)
        os.makedirs(self.old)
        self.assertEqual(self.run_tool('--apply')[0], 2)
        self.assertEqual(self.cwds()['inside'], self.old)

    def test_it_refuses_when_there_is_no_state_database(self):
        (self.home / 'state_5.sqlite').unlink()
        self.assertEqual(self.run_tool('--apply')[0], 2)


class Subagents(Fixture):
    def spawned(self, *edges, **folders):
        db = sqlite3.connect(self.home / 'state_5.sqlite')
        db.execute('create table thread_spawn_edges (parent_thread_id text not null, child_thread_id text not null primary key, status text not null)')
        for parent, child in edges:
            db.execute('insert into thread_spawn_edges values (?, ?, ?)', (IDS[parent], IDS[child], 'closed'))
        for key, cwd in folders.items():
            db.execute('update threads set cwd = ? where id = ?', (cwd, IDS[key]))
        db.commit()
        db.close()

    def test_a_subagent_listed_before_its_parent_moves(self):
        self.spawned(('zst', 'sub'), sub=self.old)
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 0, err)
        self.assertEqual(self.cwds()['sub'], self.new)

    def test_a_subagent_moves_when_its_ancestors_are_already_in_the_new_folder(self):
        self.spawned(('other', 'lookalike'), ('lookalike', 'sub'), other=self.new, lookalike=self.new, sub=self.old)
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 0, err)
        self.assertEqual([self.cwds()[k] for k in ('other', 'lookalike', 'sub')], [self.new] * 3)

    def test_the_rollout_of_an_ancestor_that_is_only_resumed_is_saved_too(self):
        self.spawned(('other', 'sub'), other=self.new, sub=self.old)
        original = (self.home / 'sessions' / 'other.jsonl').read_bytes()
        self.assertEqual(self.run_tool('--apply')[0], 0)
        backup = next((self.home / 'migrate-backups').iterdir())
        self.assertEqual((backup / 'sessions' / 'other.jsonl').read_bytes(), original)

    def test_a_subagent_whose_parent_is_in_another_folder_is_left_as_it_was(self):
        self.spawned(('other', 'sub'))
        before = self.cwds()
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 1)
        self.assertIn('ancestor', err)
        self.assertEqual((self.cwds()['sub'], self.cwds()['other']), (before['sub'], before['other']))

    def test_a_subagent_below_its_parents_folder_is_left_as_it_was(self):
        self.spawned(('inside', 'sub'))
        before = self.cwds()['sub']
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 1)
        self.assertEqual((self.cwds()['sub'], self.cwds()['inside']), (before, self.new))

    def test_an_ancestor_that_would_be_rewritten_is_not_resumed(self):
        self.spawned(('other', 'lookalike'), ('lookalike', 'sub'), other=self.new, sub=self.old)
        before = self.cwds()
        self.assertEqual(self.run_tool('--apply')[0], 1)
        self.assertEqual((self.cwds()['lookalike'], self.cwds()['sub']), (before['lookalike'], before['sub']))

    def test_the_dry_run_counts_the_subagents_that_cannot_move(self):
        self.spawned(('other', 'sub'))
        code, out, _ = self.run_tool()
        self.assertEqual(code, 0)
        self.assertIn('1 of them are subagents that cannot move', out)


class Applying(Fixture):
    def test_the_sessions_under_the_old_path_get_the_new_one_and_the_others_stay(self):
        code, out, err = self.run_tool('--apply')
        self.assertEqual(code, 0, err)
        cwds = self.cwds()
        self.assertEqual(cwds['inside'], self.new)
        self.assertEqual(cwds['zst'], self.new)
        self.assertEqual(cwds['sub'], self.new + os.sep + 'src')
        self.assertEqual(cwds['other'], str(self.base / 'work' / 'elsewhere'))
        self.assertEqual(cwds['lookalike'], self.old + '-two')

    def test_the_databases_and_the_rollouts_are_saved_before_anything_is_written(self):
        before = digest_tree(self.home)
        self.assertEqual(self.run_tool('--apply')[0], 0)
        backups = [p for p in (self.home / 'migrate-backups').iterdir() if p.is_dir()]
        self.assertEqual(len(backups), 1)
        saved = digest_tree(backups[0])
        for name in ('state_5.sqlite', 'thread_history_1.sqlite'):
            self.assertEqual(saved[name], before[name])
        for key in ('inside', 'sub', 'zst'):  # the three sessions that move, compressed one included
            matches = [n for n in saved if n.startswith('sessions') and IDS[key] not in n and n.endswith(
                ('.zst' if key == 'zst' else key + '.jsonl'))]
            self.assertTrue(matches, key)
        self.assertFalse([n for n in saved if n.endswith('other.jsonl') or n.endswith('lookalike.jsonl')])

    def test_a_compressed_rollout_is_replaced_by_codex_and_the_backup_keeps_the_original(self):
        original = (self.home / 'sessions' / 'zst.jsonl.zst').read_bytes()
        self.assertEqual(self.run_tool('--apply')[0], 0)
        self.assertFalse((self.home / 'sessions' / 'zst.jsonl.zst').exists())
        self.assertTrue((self.home / 'sessions' / 'zst.jsonl').exists())
        backup = next((self.home / 'migrate-backups').iterdir())
        self.assertEqual((backup / 'sessions' / 'zst.jsonl.zst').read_bytes(), original)

    def test_a_rollout_recorded_by_its_plain_name_but_stored_compressed_is_saved(self):
        recorded = self.home / 'sessions' / 'zst.jsonl'
        backup, missing = tool.back_up(self.home, [str(recorded)])
        self.assertEqual(missing, [])
        self.assertEqual((backup / 'sessions' / 'zst.jsonl.zst').read_bytes(),
                         (self.home / 'sessions' / 'zst.jsonl.zst').read_bytes())

    def test_a_rollout_stored_both_plain_and_compressed_keeps_both(self):
        (self.home / 'sessions' / 'zst.jsonl').write_text('plain')
        backup, missing = tool.back_up(self.home, [str(self.home / 'sessions' / 'zst.jsonl')])
        self.assertEqual(missing, [])
        self.assertEqual(sorted(p.name for p in (backup / 'sessions').iterdir()), ['zst.jsonl', 'zst.jsonl.zst'])

    def test_copying_the_backup_back_and_removing_the_new_plain_file_undoes_the_move(self):
        before = digest_tree(self.home)
        self.assertEqual(self.run_tool('--apply')[0], 0)
        backup = next((self.home / 'migrate-backups').iterdir())
        for path in backup.rglob('*'):
            if path.is_file():
                shutil.copy2(path, self.home / path.relative_to(backup))
        (self.home / 'sessions' / 'zst.jsonl').unlink()
        self.assertEqual(self.cwds()['inside'], self.old)
        self.assertEqual(self.cwds()['zst'], self.old)
        after = digest_tree(self.home)
        self.assertEqual({k: v for k, v in after.items() if not k.startswith('migrate-backups')}, before)

    def test_the_write_ahead_log_is_in_the_backup(self):
        keep = sqlite3.connect(self.home / 'state_5.sqlite')  # holds the log open, as a running Codex would
        keep.execute('pragma journal_mode=wal')
        keep.execute("update threads set cwd = cwd where id = ?", (IDS['inside'],))
        keep.commit()
        self.assertTrue((self.home / 'state_5.sqlite-wal').exists())
        self.addCleanup(keep.close)
        self.assertEqual(self.run_tool('--apply')[0], 0)
        backup = next((self.home / 'migrate-backups').iterdir())
        self.assertTrue((backup / 'state_5.sqlite-wal').exists())

    def test_a_dry_run_leaves_the_log_files_beside_the_database_as_they_were(self):
        keep = sqlite3.connect(self.home / 'state_5.sqlite')
        keep.execute('pragma journal_mode=wal')
        keep.execute("update threads set cwd = cwd where id = ?", (IDS['inside'],))
        keep.commit()
        self.addCleanup(keep.close)
        names = lambda: sorted(str(p.relative_to(self.home)) for p in self.home.rglob('*'))
        wal = (self.home / 'state_5.sqlite-wal').read_bytes()
        before = names()
        self.assertEqual(self.run_tool()[0], 0)
        self.assertEqual(names(), before)
        self.assertEqual((self.home / 'state_5.sqlite-wal').read_bytes(), wal)

    def test_two_backups_in_one_second_do_not_collide(self):
        first, _ = tool.back_up(self.home, [])
        second, _ = tool.back_up(self.home, [])
        self.assertNotEqual(first, second)

    def test_rollouts_outside_the_home_with_one_name_are_both_kept_and_a_missing_one_is_said(self):
        one, two = self.base / 'a', self.base / 'b'
        for folder in (one, two):
            folder.mkdir()
            (folder / 'rollout.jsonl').write_text(folder.name)
        backup, missing = tool.back_up(self.home, [str(one / 'rollout.jsonl'), str(two / 'rollout.jsonl'),
                                                   str(self.base / 'gone.jsonl')])
        kept = sorted(p.read_text() for p in (backup / 'rollouts-outside-the-home').rglob('rollout.jsonl'))
        self.assertEqual(kept, ['a', 'b'])
        self.assertEqual(missing, [str(self.base / 'gone.jsonl')])

    def test_archived_sessions_are_left_and_said_and_a_rerun_still_succeeds(self):
        _, out, _ = self.run_tool()
        self.assertIn('1 archived', out)
        code, out, err = self.run_tool('--apply')
        self.assertEqual(code, 0, err)
        self.assertEqual(self.cwds()['archived'], self.old)
        self.assertIn('1 archived', out)
        code, out, _ = self.run_tool('--apply')
        self.assertEqual(code, 0)
        self.assertIn('nothing to move', out)

    def test_relative_paths_are_taken_from_the_working_directory(self):
        here = os.getcwd()
        os.chdir(self.base)
        self.addCleanup(os.chdir, here)
        code, _, err = self.run_tool('--apply', old='work/old-name', new='work/new-name')
        self.assertEqual(code, 0, err)
        self.assertEqual(self.cwds()['inside'], self.new)

    def test_a_server_that_hangs_ends_the_run_with_a_failure_and_does_not_wait_for_every_session(self):
        tool.REQUEST_TIMEOUT, tool.CLOSE_TIMEOUT = 2, 2
        self.addCleanup(setattr, tool, 'REQUEST_TIMEOUT', 120)
        self.addCleanup(setattr, tool, 'CLOSE_TIMEOUT', 30)
        started = __import__('time').monotonic()
        code, _, err = self.run_tool('--apply', env={'STUB_HANG': IDS['inside']})
        self.assertEqual(code, 1)
        self.assertIn('did not answer', err)
        self.assertLess(__import__('time').monotonic() - started, 40)

    def test_what_the_database_says_decides_not_what_codex_answered(self):
        code, _, err = self.run_tool('--apply', env={'STUB_ERROR_AFTER_WRITE': IDS['inside']})
        self.assertEqual(code, 0, err)
        self.assertIn('late error', err)  # said, but the move happened

    def test_a_server_that_cannot_start_is_a_failure_not_a_traceback(self):
        self.command = [sys.executable, str(self.base / 'no-such-script.py')]
        code, _, err = self.run_tool('--apply')
        self.assertIn(code, (1, 2))
        self.assertNotIn('Traceback', err)

    def test_a_case_only_rename_is_accepted_on_windows_paths(self):
        remap = tool.remap
        self.assertEqual(remap('C:\\w\\old', 'C:\\w\\old', 'C:\\w\\Old'), 'C:\\w\\Old')

    def test_a_server_that_answers_ok_and_writes_nothing_is_a_failure(self):
        code, _, err = self.run_tool('--apply', env={'STUB_NOOP': IDS['inside']})
        self.assertEqual(code, 1)
        self.assertIn(IDS['inside'], err)
        self.assertIn('1 of 3 sessions did not move', err)

    def test_a_session_that_vanishes_from_the_database_is_a_failure(self):
        code, _, err = self.run_tool('--apply', env={'STUB_VANISH': IDS['sub']})
        self.assertEqual(code, 1)
        self.assertIn('no longer in the database', err)

    def test_a_server_that_dies_at_start_fails_every_session_and_counts_them_once(self):
        code, _, err = self.run_tool('--apply', env={'STUB_DIE': '1'})
        self.assertEqual(code, 1)
        self.assertIn('3 of 3 sessions did not move', err)
        self.assertNotIn('Traceback', err)

    def test_a_server_that_keeps_talking_still_runs_out_of_time(self):
        tool.REQUEST_TIMEOUT, tool.CLOSE_TIMEOUT = 2, 2
        self.addCleanup(setattr, tool, 'REQUEST_TIMEOUT', 120)
        self.addCleanup(setattr, tool, 'CLOSE_TIMEOUT', 30)
        started = __import__('time').monotonic()
        code, _, err = self.run_tool('--apply', env={'STUB_FLOOD': '1'})
        self.assertEqual(code, 1)
        self.assertLess(__import__('time').monotonic() - started, 15)

    def test_a_list_of_running_programs_that_cannot_be_had_is_a_refusal(self):
        class Done:
            returncode, stdout = 1, ''
        real = tool.subprocess.run
        tool.subprocess.run = lambda *a, **k: Done()
        try:
            with self.assertRaises(OSError):
                tool.running_codex_processes()
        finally:
            tool.subprocess.run = real
        out, err = io.StringIO(), io.StringIO()
        argv = ['--codex-home', str(self.home), '--codex', json.dumps(self.command), '--apply', self.old, self.new]
        def broken():
            raise OSError('no list')
        with redirect_stdout(out), redirect_stderr(err):
            code = tool.main(argv, list_processes=broken)
        self.assertEqual(code, 2)

    def test_a_codex_command_that_is_not_a_list_of_strings_is_a_refusal(self):
        self.command = [1]
        self.assertEqual(self.run_tool('--apply')[0], 2)

    def test_the_extended_length_form_of_a_rollout_inside_the_home_is_found_inside_it(self):
        if os.name != 'nt':
            self.skipTest('Windows paths only')
        path = str(self.home / 'sessions' / 'inside.jsonl')
        backup, missing = tool.back_up(self.home, ['\\\\?\\' + path])
        self.assertEqual(missing, [])
        self.assertTrue((backup / 'sessions' / 'inside.jsonl').exists())

    def test_where_an_outside_rollout_came_from_is_written_down(self):
        folder = self.base / 'elsewhere-sessions'
        folder.mkdir()
        (folder / 'r.jsonl').write_text('x')
        backup, _ = tool.back_up(self.home, [str(folder / 'r.jsonl'), ''])
        manifest = json.loads((backup / 'outside-the-home.json').read_text())
        self.assertEqual(list(manifest.values()), [str(folder / 'r.jsonl')])

    def test_a_case_only_rename_moves_the_sessions_and_a_rerun_finds_nothing(self):
        if os.name != 'nt':
            self.skipTest('case-insensitive folders are a Windows matter')
        base = self.base / 'case'
        (base / 'Case-Name').mkdir(parents=True)
        db = sqlite3.connect(self.home / 'state_5.sqlite')
        db.execute('update threads set cwd = ? where id = ?', (str(base / 'Case-Name'), IDS['inside']))
        db.commit()
        db.close()
        os.rename(base / 'Case-Name', base / 'case-name')
        self.old, self.new = str(base / 'Case-Name'), str(base / 'case-name')
        code, out, err = self.run_tool('--apply')
        self.assertEqual(code, 0, err)
        self.assertEqual(self.cwds()['inside'], self.new)
        code, out, _ = self.run_tool('--apply')
        self.assertIn('nothing to move', out)

    def test_a_case_only_rename_with_a_server_that_does_nothing_is_a_failure(self):
        if os.name != 'nt':
            self.skipTest('case-insensitive folders are a Windows matter')
        base = self.base / 'case2'
        (base / 'Case-Name').mkdir(parents=True)
        db = sqlite3.connect(self.home / 'state_5.sqlite')
        db.execute('update threads set cwd = ? where id = ?', (str(base / 'Case-Name'), IDS['inside']))
        db.commit()
        db.close()
        os.rename(base / 'Case-Name', base / 'case-name')
        self.old, self.new = str(base / 'Case-Name'), str(base / 'case-name')
        code, _, err = self.run_tool('--apply', env={'STUB_NOOP': IDS['inside']})
        self.assertEqual(code, 1)

    def test_two_folders_that_differ_only_in_case_on_a_case_sensitive_system_are_two_folders(self):
        if os.name == 'nt':
            self.skipTest('Windows folders do not differ in case')
        for name in ('Old-Name', 'old-name'):
            os.makedirs(self.base / 'work' / name, exist_ok=True)
        self.old, self.new = str(self.base / 'work' / 'Old-Name'), str(self.base / 'work' / 'old-name')
        self.assertEqual(self.run_tool('--apply')[0], 2)

    def test_a_backup_that_fails_leaves_no_half_backup_behind(self):
        real = tool.shutil.copy2
        def failing(source, target, *a, **k):
            if str(source).endswith('sub.jsonl'):
                raise OSError(28, 'No space left on device')
            return real(source, target, *a, **k)
        tool.shutil.copy2 = failing
        try:
            code, _, err = self.run_tool('--apply')
        finally:
            tool.shutil.copy2 = real
        self.assertEqual(code, 2)
        self.assertEqual(list((self.home / 'migrate-backups').iterdir()), [])
        self.assertEqual(self.cwds()['inside'], self.old)

    def test_a_new_folder_spelled_unlike_the_disk_is_refused_on_windows(self):
        if os.name != 'nt':
            self.skipTest('Windows spells folders back in the case they were made in')
        self.new = self.new.upper()
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 2)
        self.assertIn('as it is on disk', err)

    def test_the_shared_memory_file_of_the_database_is_in_the_backup(self):
        keep = sqlite3.connect(self.home / 'state_5.sqlite')
        keep.execute('pragma journal_mode=wal')
        keep.execute("update threads set cwd = cwd where id = ?", (IDS['inside'],))
        keep.commit()
        self.addCleanup(keep.close)
        self.assertTrue((self.home / 'state_5.sqlite-shm').exists())
        self.assertEqual(self.run_tool('--apply')[0], 0)
        backup = next((self.home / 'migrate-backups').iterdir())
        self.assertTrue((backup / 'state_5.sqlite-shm').exists())

    def test_a_root_keeps_its_separator(self):
        self.assertEqual(tool.remap('C:\\old', 'C:\\old', 'X:\\'), 'X:\\')
        self.assertEqual(tool.remap('/w', '/w', '/'), '/')

    def test_the_spelling_on_disk_is_read_from_the_listing_of_each_parent(self):
        if os.name != 'nt':
            self.skipTest('Windows folds the case of names')
        base = Path(tempfile.mkdtemp())
        try:
            (base / 'Real' / 'Sub').mkdir(parents=True)
            spelled = tool._as_spelled_on_disk(str(base / 'REAL' / 'sub'))
            self.assertEqual(spelled, str(base / 'Real' / 'Sub'))
            self.assertIsNone(tool._as_spelled_on_disk(str(base / 'Real' / 'Sub')))
            self.assertIsNone(tool._as_spelled_on_disk(str(base / 'Real' / 'missing')))
            lower_drive = str(base)[0].lower() + str(base)[1:]  # only the drive letter's case differs
            self.assertIsNone(tool._as_spelled_on_disk(lower_drive + '\\Real'))
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_a_short_alias_in_the_path_does_not_hide_a_misspelt_name_below_it(self):
        if os.name != 'nt':
            self.skipTest('Windows folds the case of names')
        base = Path(tempfile.mkdtemp())
        try:
            (base / 'Real').mkdir()
            alias = str(base.parent / 'ALIAS~1')  # a name the parent's listing does not hold
            real_listdir = os.listdir
            os.listdir = lambda path: real_listdir(base if str(path) == alias else path)
            try:
                spelled = tool._as_spelled_on_disk(alias + '\\REAL')
            finally:
                os.listdir = real_listdir
            self.assertEqual(spelled, alias + '\\Real')
        finally:
            shutil.rmtree(base, ignore_errors=True)

    def test_the_help_text_keeps_its_line_breaks_so_its_example_stays_whole(self):
        out = io.StringIO()
        with redirect_stdout(out), self.assertRaises(SystemExit):
            tool.main(['--help'])
        example = next(line for line in out.getvalue().splitlines() if '"C:\\\\Program Files' in line)
        self.assertEqual(json.loads(example[example.index('['):example.rindex(']') + 1])[0], 'C:\\Program Files\\x\\codex.exe')

    def test_a_folder_that_cannot_be_examined_counts_as_still_there(self):
        real = os.lstat
        def denied(path, *a, **k):
            raise PermissionError(13, 'denied')
        os.lstat = denied
        try:
            self.assertTrue(tool._still_there(self.home / 'no-such-folder'))  # os.path.exists would say False
        finally:
            os.lstat = real
        self.assertFalse(tool._still_there(self.home / 'no-such-folder'))

    def test_a_backup_folder_that_cannot_be_removed_is_named_in_a_warning(self):
        real_copy, real_rmtree = tool._copy_into, tool.shutil.rmtree
        def copy_then_fail(home, target, rollouts):
            real_copy(home, target, rollouts)
            raise OSError(28, 'full')
        tool._copy_into = copy_then_fail
        tool.shutil.rmtree = lambda *a, **k: None  # removal does nothing: the folder stays
        try:
            code, _, err = self.run_tool('--apply')
        finally:
            tool._copy_into, tool.shutil.rmtree = real_copy, real_rmtree
        self.assertEqual(code, 2)
        self.assertIn('could not be removed', err)
        self.assertIn('migrate-backups', err)

    def test_a_read_only_file_in_a_failed_backup_does_not_keep_the_folder(self):
        if os.name != 'nt':
            self.skipTest('the case is a Windows one')
        first = self.home / 'sessions' / 'inside.jsonl'
        os.chmod(first, 0o444)
        real = tool.shutil.copy2
        def failing(source, target, *a, **k):
            if str(source).endswith('sub.jsonl'):
                raise OSError(32, 'in use')
            return real(source, target, *a, **k)
        tool.shutil.copy2 = failing
        try:
            code, _, _ = self.run_tool('--apply')
        finally:
            tool.shutil.copy2 = real
            os.chmod(first, 0o666)
        self.assertEqual(code, 2)
        self.assertEqual(list((self.home / 'migrate-backups').iterdir()), [])

    def test_a_pre_release_is_not_the_checked_version(self):
        code, _, err = self.run_tool('--apply', env={'STUB_VERSION': '0.180.0-alpha.1'})
        self.assertEqual(code, 2)

    def test_a_missing_codex_and_an_empty_database_are_refusals(self):
        self.command = [str(self.base / 'no-such-program')]
        self.assertEqual(self.run_tool('--apply')[0], 2)
        self.command = [sys.executable, str(self.stub)]
        (self.home / 'state_5.sqlite').write_bytes(b'')
        code, _, err = self.run_tool('--apply')
        self.assertEqual(code, 2)
        self.assertNotIn('Traceback', err)

    def test_a_second_run_finds_nothing_and_changes_nothing(self):
        self.assertEqual(self.run_tool('--apply')[0], 0)
        before = digest_tree(self.home)
        (self.home / 'stub-requests.log').unlink()
        code, out, _ = self.run_tool('--apply')
        self.assertEqual(code, 0)
        self.assertIn('nothing to move', out)
        self.assertEqual(digest_tree(self.home), before)
        self.assertFalse((self.home / 'stub-requests.log').exists())  # Codex was not even started

    def test_a_session_codex_cannot_resume_is_named_and_the_run_fails(self):
        code, out, err = self.run_tool('--apply', env={'STUB_FAIL_ON': IDS['sub']})
        self.assertEqual(code, 1)
        self.assertIn(IDS['sub'], err)
        self.assertEqual(self.cwds()['sub'], self.old + os.sep + 'src')
        self.assertIn('backup', (out + err).lower())

    def test_what_is_not_moved_is_said(self):
        _, out, _ = self.run_tool('--apply')
        for word in ('trust', 'desktop', 'new turn'):
            self.assertIn(word, out)


if __name__ == '__main__':
    unittest.main()
