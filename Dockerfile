# Ruby image that carries the migration code and the `db` CLI.
#
# Alpine-based: the Debian-based ruby image carries dozens of HIGH/CRITICAL
# vulnerabilities, this one none (CI scans the built image with Trivy). Both
# stages use the same base, pinned by digest (Dependabot keeps it current).

# --- gems: compile the native extensions (bigdecimal, json) -------------------
FROM ruby:4.0.10-alpine3.24@sha256:9d3416708d4f434a62bf265a865deab75d376cc1d260c71651c9fb8708dbb2e7 AS gems

# A C toolchain for the gems with native extensions (the pg gem ships
# precompiled, with its own libpq, so no libpq-dev is needed), and the newest
# RubyGems and Bundler (the version Gemfile.lock was bundled with): the image
# ships older ones.
RUN apk add --no-cache "build-base~0.5" \
    && gem update --system 4.0.24 --no-document

WORKDIR /app

# Only the runtime gems: the development and test tooling stays out of the image.
ENV BUNDLE_WITHOUT="development:test" \
    BUNDLE_FROZEN="true"
COPY Gemfile Gemfile.lock .ruby-version ./
RUN bundle install --jobs 4 --retry 3 \
    && rm -rf /usr/local/bundle/cache

# --- runtime ----------------------------------------------------------------
FROM ruby:4.0.10-alpine3.24@sha256:9d3416708d4f434a62bf265a865deab75d376cc1d260c71651c9fb8708dbb2e7

# psql (`db console`) and pg_isready (bin/entrypoint.sh), matching the
# PostgreSQL 18 server of docker-compose.yml.
RUN apk add --no-cache "postgresql18-client~18" \
    && gem update --system 4.0.24 --no-document

# Run as an unprivileged user. Its uid/gid default to 1000 and can be set to
# the host user's (the Makefile does), so that files written to the bind mount
# (`db scan`, `db baseline`, `make lock`) belong to whoever runs the commands.
ARG APP_UID=1000
ARG APP_GID=1000
RUN addgroup -g "${APP_GID}" app \
    && adduser -D -u "${APP_UID}" -G app app

WORKDIR /app
ENV BUNDLE_WITHOUT="development:test"
COPY --from=gems /usr/local/bundle /usr/local/bundle

# The base image ships json 2.18.0 as a default gem, which is affected by
# CVE-2026-33210 (CRITICAL, fixed in 2.19.2). The bundle carries the newest
# json (see Gemfile.lock), so the default copy is removed, and the build fails
# unless `require "json"` now loads a fixed release.
RUN rm -r /usr/local/lib/ruby/gems/4.0.0/specifications/default/json-*.gemspec \
          /usr/local/lib/ruby/4.0.0/json /usr/local/lib/ruby/4.0.0/json.rb \
          /usr/local/lib/ruby/4.0.0/*-linux-musl/json \
    && ruby -rjson -e 'abort "json #{JSON::VERSION} is vulnerable" if Gem::Version.new(JSON::VERSION) < Gem::Version.new("2.19.2")'

# Copy the rest of the project.
COPY --chown=app:app . .

USER ${APP_UID}:${APP_GID}

# Put the CLI on PATH so `db <command>` works from anywhere in the container.
ENV PATH="/app/bin:${PATH}"

# A one-shot command-line container (`docker compose run --rm app db ...`):
# there is no long-running service to probe.
HEALTHCHECK NONE

ENTRYPOINT ["bin/entrypoint.sh"]
CMD ["db", "help"]
