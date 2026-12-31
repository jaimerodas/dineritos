# syntax=docker/dockerfile:1

# Production image for Kamal. Ruby version pinned to .ruby-version.
ARG RUBY_VERSION=4.0.10
ARG RUSTLEDGER_VERSION=0.25.0
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

WORKDIR /app

ENV RACK_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development:test" \
    MALLOC_ARENA_MAX="2" \
    TZ="America/Mexico_City"

# git: LedgerRepo shells out to it. openssh-client: ssh for the deploy key of a
# ledger remote, and ssh-keygen to make that key. ca-certificates: HTTPS to OpenAI,
# S3 and GitHub.
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y git openssh-client ca-certificates && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Throw-away stage: puma and nio4r compile native extensions.
FROM base AS build

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

COPY Gemfile Gemfile.lock .ruby-version ./
RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache

# rustledger: the reports run `rledger query` on the ledger. One static musl binary.
ARG RUSTLEDGER_VERSION
ADD --checksum=sha256:d384c60a1718fcae84b57eb8cbf7140f19076e67e37e3c5bc902d935e551ade5 \
    https://github.com/rustledger/rustledger/releases/download/v${RUSTLEDGER_VERSION}/rustledger-v${RUSTLEDGER_VERSION}-x86_64-unknown-linux-musl.tar.gz \
    /tmp/rustledger.tar.gz
RUN tar -xzf /tmp/rustledger.tar.gz -C /usr/local/bin rledger && rm /tmp/rustledger.tar.gz

FROM base

COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /usr/local/bin/rledger /usr/local/bin/rledger
COPY . .

# /data is the Kamal volume: dineritos.sqlite3, and ledgers/<id>/ for each ledger.
# A named volume copies this directory's ownership on first mount.
RUN groupadd --system app && useradd --system --gid app --create-home app && \
    mkdir -p /data && chown -R app:app /data /app
USER app

# The order of the key exchanges in TLS. git and ssh do not get it (LedgerRepo::CLEAN_ENV).
ENV OPENSSL_CONF="/app/config/openssl.cnf"

EXPOSE 9292
CMD ["bundle", "exec", "puma", "-C", "config/puma.rb", "config.ru"]
