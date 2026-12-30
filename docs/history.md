<p align="right"><a href="../README.md">← Back to README</a></p>

# History

Bugs worth recognising if they come back.

## fetch_all ran a stale clone's lock for minutes

A pre-rename duplicate clone in the owner's `F:\Godot` tree pinned retired pack versions (fc-surf-dm-maps 1.2.4/1.2.5) and the retired origins `x-tmc-storez` and `dev.dotgames.org`. `tools/fetch_all` fetches every `content.lock.json` under the projects folder, so it printed hundreds of 404 retries (4 tries each, with backoff) and never said which folder was at fault.

Now `fetch_all.sh` / `fetch_all.ps1` announce each lock with its folder and origin, and skip a lock whose origin host is in `tools/retired_origins.txt` with a `STALE lock in <dir>` line, counted as skipped (a failure only with `--strict` / `-Strict`) and listed in the summary. Nothing is ever deleted: the line tells the owner to pull or remove the clone. The skip only applies when the lock's origin would really be contacted: with `--cdn`, `GS_CDN_URL` or `GS_PACKS_FROM` (environment or `.env`) the origin is unused, so the dev VM, whose live repos still carry a `dev.dotgames.org` origin, skips nothing. A pin that answers HTTP 404 now fails at once (each base is asked once), and the FAILED line names the lock file; only 5xx and network errors are retried. Test: `tests/test_fetch_stale.sh`.
