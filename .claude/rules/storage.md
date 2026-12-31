---
paths:
  - "lib/s3.rb"
  - "lib/local_pdfs.rb"
  - "lib/ledger_repo.rb"
  - "lib/db.rb"
  - "db/*.sql"
  - "config/known_hosts"
  - "test/s3_test.rb"
  - "test/local_pdfs_test.rb"
  - "test/ledger_repo_test.rb"
---

# The bucket, git and the database

- `S3` is a small SigV4 client over `Net::HTTP`. `uri_encode` is the only place that turns a space into `%20`. The tests replay two official AWS test vectors.
- `LocalPdfs` has the same five methods as `S3` (`put`, `get`, `list`, `presigned_url`, `delete_prefix`) on disk. Both raise `S3::Error` for a missing object. `put` sends a PDF unless the caller names another `content_type`.
- `LedgerRepo` runs git as a subprocess (see "Git subprocesses"). `LedgerRepo.for(ledger)` uses the ledger's deploy key (`ledgers/<id>/deploy_key`), the only credential that git gets. A ledger without one has no remote, so its commits stay local.
  - ssh runs with `StrictHostKeyChecking=yes` and `config/known_hosts`, the published RSA host keys of github.com and gitlab.com. Leave out their Ed25519 and P-256 keys, which NIST disallows after 2027. When a host rotates its key, replace its line.
  - `clone` and `add_remote` accept only `git@<host>:<path>` or `ssh://git@<host>/<path>`, with a host from `config/known_hosts`. This is the trust boundary. A local path or `file://` would clone the ledger of another user, and `ext::` or a leading `-` would run a command.
  - Every git call runs with `-c core.symlinks=false`. A symlink from the person's remote could otherwise point an editor's write at another ledger.
  - `clone` refuses a tree larger than 100 MB before it writes the files. A later pull has no size limit.
  - `commit_and_push` is `commit` (every change of the clone) and then `sync` (a pull with rebase, and a push).
  - `keygen` makes a P-384 key, because GitHub takes no post-quantum key yet. It refuses to replace a key.
- `DB` is one SQLite connection behind a Monitor, which is reentrant, so a transaction can call `execute`. At boot, each `db/<n>_*.sql` above `PRAGMA user_version` runs in its own transaction. Money is an integer of millionths, never a float.
