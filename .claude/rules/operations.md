---
paths:
  - "config/deploy.yml"
  - "config/puma.rb"
  - ".kamal/**/*"
  - "Dockerfile"
  - ".env.example"
  - ".ruby-version"
  - "bin/dev"
  - "bin/backup"
  - "bin/backup-host"
  - "bin/restore"
  - "lib/backup.rb"
  - "docs/setup.md"
  - "docs/restore.md"
  - "test/backup_test.rb"
---

# Operations and the environment

## Environment variables

| Variable | Purpose |
|---|---|
| `DATA_DIR` | The volume: the database and `ledgers/`. |
| `ADMIN_EMAIL` | The first admin, made at boot when there is none. In 1Password, the field is `admin_email`. `bin/dev` uses `admin@localhost`. |
| `LEDGER_DIR`, `LEDGER_MAIN_FILE` | Read only when the database has no ledger: `Migration` adopts that clone and records its main file (default `main.beancount`). |
| `LLM_PROVIDER`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY` | `LLM_PROVIDER` is `openai` (default) or `anthropic`. Without the key of that provider, `LLM.client` is nil and the app cannot classify or extract. The model names are in `prompts/*/spec.json`, so a change of provider changes them too. |
| `LLM_TIMEOUT` | Default 900 s. It is the poll deadline for OpenAI and the read timeout for Anthropic. |
| `SESSION_SECRET` | Signs the session cookie (30 days). rack-session needs 64 bytes or more. A new secret logs out every device. In 1Password, the field is `session_secret`. `bin/dev` sets a fixed one. |
| `APP_URL` | The base of the sign-in links (`https://frijolero.pati.to`) and of the Bandeja link in the answer of `/api/upload`, and the origin and site of the passkeys. The links never come from the request's Host header, because a forged header could point a link at another site. `bin/dev` uses `http://localhost:$PORT`. |
| `POSTMARK_API_TOKEN`, `MAIL_FROM` | The sign-in emails go through the HTTP API of Postmark, because DigitalOcean blocks SMTP. Without the token, `Postmark.deliver` writes the email to the log. In 1Password, the field is `postmark_api_token`. |
| `BANXICO_TOKEN` | The dollar rate of each closed month (`DollarRates` in `statement.md`). The token comes from a page with a captcha, with no account. Without it, nothing asks. In 1Password, the field is `banxico_token`. |
| `S3_ENDPOINT`, `S3_BUCKET`, `S3_KEY_ID`, `S3_KEY` | Any S3-compatible store (B2 in production). The endpoint is a bare host. With none of the four, the PDFs go to disk (`LocalPdfs`). With only some, `S3.from_env` raises and names the missing ones. It also removes whitespace from the keys: a stray space from 1Password once caused `Signature validation failed`. |
| `S3_REGION`, `S3_PATH_STYLE` | Optional. The default region is the second segment of the endpoint, which is correct for B2 and AWS. R2 needs `auto`, Hetzner its location, and DigitalOcean and MinIO `us-east-1`. `S3_PATH_STYLE=1` puts the bucket in the path, for MinIO on localhost or a bucket name with a dot. |
| `PUMA_THREADS` | The size of the thread pool (3 in production). |
| `RLEDGER` | The rustledger binary for the reports and the error check (default `rledger` on the PATH). The image has 0.25.0. On the laptop: `brew install rustledger`. |
| `TZ` | `America/Mexico_City`, set in the Dockerfile. `Date.today` and the job times follow it. |

## Operations

- **Deploy.** Kamal 2 with `config/deploy.yml`, which holds the droplet, the host, the image and the bucket. The image is built for amd64 on the laptop. The volume is `frijolero_data:/data`. A deploy takes about 40 s.
- **After the deploy that brings `db/8`.** Run `kamal app exec --reuse 'bin/cfdi-reread'` once. It reads the XML of each payment receipt from the bucket again (192 reads for the first ledger) and fills what the row of a receipt keeps since then (see `cfdi.md`). Until it runs, an old receipt shows 0.00 and no invoice knows its payments. A second run does nothing.
- **Secrets.** `.kamal/secrets` gets each secret from a 1Password item with `kamal secrets fetch --adapter 1password`. The Kamal parser has no line continuations, so each command is one line. The fields are `kamal_registry_password`, `openai_api_key`, `session_secret`, `postmark_api_token`, `b2_key_id`, `b2_application_key`, `admin_email` and `banxico_token`. A missing field fails the deploy. The `kamal secrets fetch` line must name every field that an `extract` line reads. The fetch gets only the fields that it names, and the deploy of the database failed on a field that was missing there. The values that are not secret, `b2_bucket` and `b2_endpoint`, are in `deploy.yml`.
- **1Password.** `kamal` and `ssh` to the droplet work only while the 1Password app is unlocked. The `op` prompt and the SSH agent go through it.
- **Memory.** The cap is 256 MiB. Right after a boot, production uses 35 to 42 MiB of cgroup memory. Ruby keeps the heap of its largest request: after 13 days up, production used 99.6 MiB (81 MiB of heap), with a peak of 120.6 MiB. A report adds an `rledger` child of about 18 MB for less than 0.1 s. kamal-proxy refuses a request body over 100 MB (`proxy.buffering.max_request_body`); its default is 1 GB.
- **Image.** `ruby:<version>-slim`, two stages, user `app`, `TZ=America/Mexico_City`. It installs `git` and `openssh-client` (ssh and ssh-keygen, for the deploy keys) and downloads `rledger` with a pinned checksum. `templates/` is in the image, for `NewLedger`. The base image already has `tzdata`. `Gemfile.lock` pins the Bundler that the image ships, so the build installs no other one.
- **Ruby bump.** The version is in three places: `.ruby-version`, `ARG RUBY_VERSION` in the `Dockerfile`, and `Gemfile.lock` (`bundle update --ruby`). The Gemfile reads `.ruby-version`, and Bundler refuses any other patch release. Then run `docker run --rm --platform linux/amd64 ruby:<version>-slim bundle -v` and pin that Bundler with `bundle update --bundler=<it>`.
- **Backups.** `.kamal/hooks/post-deploy` installs a daily backup on the host, as the other apps there do:
  - It copies `bin/backup-host` to `/usr/local/bin/frijolero-backup`, writes the B2 keys to `/etc/frijolero-backup.env` (mode 600), and adds `/etc/cron.d/frijolero-backup`, which runs at 10:15 UTC. The log is `/var/log/frijolero-backup.log`.
  - The hook reads the B2 keys with `kamal secrets print`, so a deploy asks 1Password once more. Never `source .kamal/secrets` in bash. Bash splits the unquoted `$SECRETS` at a space inside a value, and on 2026-10-26 the failed `kamal secrets extract` printed every secret in the deploy output. The hook also strips whitespace from the keys, because `b2_application_key` once had a stray space.
  - The script runs `bin/backup` in the web container and uploads the archive to `frijolero/daily/` in the bucket. A lifecycle rule of the bucket deletes each archive after 30 days (see Bucket rules).
  - The archive (`lib/backup.rb`) holds a copy of the database through SQLite's online backup API, a verified git bundle of each ledger with its origin, and the job logs. It holds no PDFs, no uploads and no deploy keys.
  - `bin/backup` runs in a process of its own, so `Ledger.lock` cannot cover it. git's atomic ref updates keep each bundle whole.
  - `bin/restore <archive> <empty dir>` and `docs/restore.md` are the way back. To run the first backup by hand: `ssh root@<host> /usr/local/bin/frijolero-backup`.
- **Bucket rules.** A B2 bucket keeps every version of a file. An S3 DELETE only hides the file, and the hidden file is still stored and billed. Two lifecycle rules, set by hand in the B2 console, do the real delete. The bucket is shared with other apps, so each rule names a prefix of Frijolero:
  - `frijolero/ledgers/`: delete hidden files 30 days after they are hidden. This covers the PDFs of a deleted ledger and the old versions that "Sobrescribir" leaves.
  - `frijolero/daily/`: hide each archive 30 days after its upload, and delete it 1 day later.
  - So a deleted ledger can come back by hand for 30 days (see `docs/restore.md`), and after that nothing of it is left.
- **Failed jobs.** The PDF stays in `/data/ledgers/<id>/incoming/<token>/`, and the upload shows in the Bandeja. A successful retry removes it, and so does Descartar. Nothing removes a directory without a PDF, which a job that fails after the extraction leaves.
