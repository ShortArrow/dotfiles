# When to use it

Use this script after moving or renaming a folder whose sessions are recorded by Codex. It was checked only with Codex `0.180.0` and refuses any other version.

# Steps

1. Close Codex and the desktop app, including any background Codex server.
2. Make sure the new folder exists. The old folder must no longer exist, except that on Windows the old and new names may be the same folder differing only in letter case. On Windows, the script walks the new path from the root, listing each parent folder. It refuses with exit code 2, naming the spelling on disk, when a folder name differs from the listed name in letter case. The drive letter, server, and share are not checked. A name that the parent's listing does not hold, such as a short 8.3 alias, is passed over and the names below it are still checked. A junction or subst target is not followed beyond what its parent lists. A folder that cannot be listed ends the walk without a refusal.
3. Run the script with the old and new folder paths. It performs a dry run by default. A drive root supplied as NEW keeps its separator, such as `X:\`.
4. Review the dry-run output. When no session can move, it prints the archived count when that count is above 0, then `nothing to move`, and stops. Otherwise, it prints the number of sessions that would move, the archived count when that count is above 0, a note naming running Codex processes with their ids when any are found, and the items that are not moved. It does not report session ids or paths.
5. Run it again with `--apply` to make the changes.
6. Keep the reported backup folder until you are sure the migration worked.
7. If the run partially fails, run the same `--apply` command again to retry the remaining sessions.

# What changes on the machine

The script asks Codex's app server to update each selected session's working directory. When a subagent cannot be resumed because a required ancestor’s post-move directory is wrong, the script holds it and everything below it unchanged; with `--apply`, the script lists each held session that was due to move on a failed line and exits 1, while a held ancestor not due to move gets no line. It does not edit session files because Codex keeps the working directory in several places and addresses rollout files by byte offset. Codex may replace a compressed rollout with a plain `.jsonl` rollout. A backup is created under the Codex home in `migrate-backups`.

Before applying changes, the script backs up `state_5.sqlite` and `thread_history_1.sqlite` when they exist, their `-wal` and `-shm` files, the rollouts of sessions to move, and the rollouts of the parents resumed for those sessions. If Codex stores a rollout compressed, as a `.zst` file next to the recorded name, the backup preserves that stored file. Rollouts outside the Codex home are stored under `rollouts-outside-the-home`, with `outside-the-home.json` recording their original paths.

If backup creation fails because of a file-system error, the script tries to remove the unfinished backup folder. If it cannot remove it, it prints a warning naming the folder and leaves it in place; the `migrate-backups` parent then is not empty. A folder whose existence cannot be determined is treated as still there and warned about. Unexpected errors in the script's own work end with exit code 1 and an `error:` line. Sessions that did not move are listed on `failed:` lines. Ctrl+C is not handled specially.

When the Codex program started for the version check exceeds its time limit, the script stops waiting and tries to stop it and what it started. On Windows, a program that already exited while a child of it is still running may leave that child running.

The desktop app's project list and catalog are not changed. Codex may ask you to trust the new folder again, and project hooks may need to be trusted again.

# Exit status

Exit code 0 means nothing was refused or failed: the command was a dry run, an applied move succeeded, nothing needed moving, Codex reported an error for a session but the state database shows the new path, or a rollout was missing from the backup. In the latter cases, a `note:` line or warning is printed; exit code 0 does not mean that no message was printed. Exit code 1 means something failed. Exit code 2 means the operation was refused or argparse reported an argument error. Refusals include an unrecognized or timed-out Codex command, a malformed `--codex` value, and a mismatch between a folder name and the name held by its parent folder's listing.

# Undoing it

Close Codex first. If several backups exist, use the first backup made by the move you are undoing. That first backup holds the paths from before that move. A retry after a run that moved nothing makes a backup that also holds the old paths, but the first backup is still the right choice. Restoring the database drops whatever Codex recorded after that backup and puts the old paths back in Codex's records. The project folder itself must be back at its old location for the sessions to match it; moving the folder is not done by this script.

Delete `state_5.sqlite-wal`, `state_5.sqlite-shm`, `thread_history_1.sqlite-wal`, and `thread_history_1.sqlite-shm` from the Codex home if they are present. Copy the files in the backup folder back to the same relative places, but leave out `outside-the-home.json` and the `rollouts-outside-the-home` folder. Those are put back by the manifest, to the paths it names. For each file under `rollouts-outside-the-home`, copy it back to the path named by `outside-the-home.json`. If a compressed rollout was replaced by a plain `.jsonl` file, delete that plain `.jsonl` after restoring the compressed file.

Copying only the main database file is not enough; the accompanying write-ahead log and shared-memory files may also be part of the saved state.

# What is not moved

- Lists that Codex builds by scanning session files, including the default `thread/list`, `exec resume`, and the picker when the state database cannot answer, can still show the old path until the session has a new turn. The picker and `resume --last` read the state database first, which is updated.
- Subagents that could not be resumed, and everything under them, were not moved.
- Archived sessions under the old path stay there because Codex refuses to resume them. Unarchive them with `codex unarchive`, then run the script again.
- The desktop app's own project list and catalog keep the old path.
- Codex asks again whether to trust the new folder, and the project's hooks need to be trusted again.
- Paths inside conversation text, tool output, and history stay as they were.
- A compressed rollout can be replaced by a plain one next to it. The backup keeps the original.
- A rollout reported as missing is not included in the backup.

The script statements above come from its code and tests. The statements about Codex behaviour—including byte-offset addressing, `thread/resume` recording the path, which lists read the state database, refusal to resume archived sessions, renewed trust prompts, desktop app state, and compressed-rollout replacement—come from Codex's source and runs against a throwaway home with Codex `0.180.0`; they are not established by this repository's tests, which use a stub.

The guide and module docstring were written by Codex, version `0.180.0`.
