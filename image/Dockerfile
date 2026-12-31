# GitHub Actions runner image modeled on GitHub's hosted ubuntu-24.04 image.
#   FLAVOR=standard  git, gh, docker, python, node, build tools, kubectl, helm
#   FLAVOR=full      + Go, Java, .NET, Rust, Ruby, PHP, PowerShell,
#                      Chrome/Firefox, AWS/Azure/GCP CLIs, ansible, kind
#   FLAVOR=full-plus full + a pinned backend/CI toolchain: bun, Valkey, lsof,
#                      nats-server, openfga, goose, OpenBao, Temporal CLI,
#                      TigerBeetle, typst, buf, protoc-gen-go(-connect),
#                      golangci-lint, gosec, gitleaks, actionlint, kubeconform
#
# The runner binaries themselves are NOT baked in: they live in the per-runner
# directory bind-mounted at the same path on the host, so the runner can
# self-update and so container jobs get correct host paths.
FROM ubuntu:24.04@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852

LABEL com.quavon.gha-runner=true

ARG FLAVOR=standard
ARG NODE_MAJOR=22

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    RUNNER_FLAVOR=${FLAVOR} \
    RUNNER_LOGRETENTION=7 \
    WORKER_LOGRETENTION=7 \
    ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/gha/hooks/job-started.sh \
    ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/opt/gha/hooks/job-completed.sh

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Bootstrap only what the step runner needs; 00-base installs the rest.
# Retry downloads: mirrors, PPAs and GitHub answer 503/504 now and then.
# dpkg without fsync: on LVM over a spinning disk every package would wait for
# the platter. Safe here - a build that dies mid-way just rebuilds the layer.
RUN printf 'Acquire::Retries "5";\nAcquire::http::Timeout "60";\nAcquire::https::Timeout "60";\n' \
      >/etc/apt/apt.conf.d/80-retries \
 && printf 'retry = 5\nretry-all-errors\nretry-delay = 5\n' >/root/.curlrc \
 && echo force-unsafe-io >/etc/dpkg/dpkg.cfg.d/80-unsafe-io \
 && apt-get update -qq \
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg sudo \
 && rm -rf /var/lib/apt/lists/*

COPY scripts/lib.sh scripts/run-step.sh /opt/gha/build/

# One layer per step: cached rebuilds, skipped steps are no-ops. Each script is
# copied just before its step, so an edit keeps the layers before it.
COPY scripts/00-base.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 00-base       "$FLAVOR"
COPY scripts/10-git.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 10-git        "$FLAVOR"
COPY scripts/20-docker.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 20-docker     "$FLAVOR"
COPY scripts/30-python.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 30-python     "$FLAVOR"
COPY scripts/31-node.sh /opt/gha/build/
RUN NODE_MAJOR="$NODE_MAJOR" /opt/gha/build/run-step.sh 31-node "$FLAVOR"
COPY scripts/40-cli.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 40-cli        "$FLAVOR"
COPY scripts/50-go.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 50-go         "$FLAVOR"
COPY scripts/51-java.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 51-java       "$FLAVOR"
COPY scripts/52-dotnet.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 52-dotnet     "$FLAVOR"
COPY scripts/53-rust.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 53-rust       "$FLAVOR"
COPY scripts/54-languages.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 54-languages  "$FLAVOR"
COPY scripts/55-powershell.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 55-powershell "$FLAVOR"
COPY scripts/56-browsers.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 56-browsers   "$FLAVOR"
COPY scripts/57-cloud.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 57-cloud      "$FLAVOR"
COPY scripts/58-ci-stack.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 58-ci-stack   "$FLAVOR"
COPY scripts/99-finalize.sh /opt/gha/build/
RUN /opt/gha/build/run-step.sh 99-finalize   "$FLAVOR"

COPY --chmod=0755 entrypoint.sh /opt/gha/entrypoint.sh
COPY --chmod=0755 hooks/ /opt/gha/hooks/
COPY --chmod=0755 tools/gha-cleanup tools/gha-patch-runner tools/gha-git-cache tools/gha-apt-proxy /usr/local/bin/
RUN echo 'Acquire::http::Proxy-Auto-Detect "/usr/local/bin/gha-apt-proxy";' >/etc/apt/apt.conf.d/01gha-apt-proxy

USER runner
WORKDIR /home/runner
ENTRYPOINT ["/opt/gha/entrypoint.sh"]
