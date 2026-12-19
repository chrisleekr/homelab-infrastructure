# syntax=docker/dockerfile:1
FROM alpine:3.25.1

ARG TARGETPLATFORM
ARG BUILDPLATFORM
ARG TARGETARCH

# https://dl.k8s.io/release/stable.txt
ARG KUBECTL_VERSION=1.37.4
# https://github.com/helm/helm/releases
ARG HELM_VERSION=4.3.3
# https://github.com/opentofu/opentofu/releases
ARG OPENTOFU_VERSION=1.13.12
ARG OPENTOFU_SHA256_AMD64=8b3aaaedb04ee0744419d9af85b19f86f7c2e9573c1624bb6cadd3d7ed4634db
ARG OPENTOFU_SHA256_ARM64=b7e63253f186194c3b6f3a394dc6b80ee3eda728d65014997cc38cec9d40f6cc
# https://github.com/go-task/task/releases
ARG TASKFILE_VERSION=3.55.0
# https://github.com/aquasecurity/trivy/releases
ARG TRIVY_VERSION=0.77.0
# https://github.com/terraform-linters/tflint/releases
ARG TFLINT_VERSION=v0.66.0
ARG TFLINT_SHA256_AMD64=22be11cadc25cd02401e94c0ccc91aa63467debb8485c2a755d98f4c0a9d1e2e
ARG TFLINT_SHA256_ARM64=1105a0a5ddee7cdac7957a3475571a946b839192ea1bc0c722c6c4686001067e
# https://github.com/bitwarden/sdk-sm/releases
ARG BWS_VERSION=2.1.0
# https://github.com/oracle/oci-cli/releases
ARG OCI_CLI_VERSION=3.99.0

# Fail before installing target-specific binaries into a mismatched base image.
RUN case "${TARGETARCH}:$(apk --print-arch)" in \
  amd64:x86_64|arm64:aarch64) ;; \
  *) echo "target architecture mismatch: TARGETARCH=${TARGETARCH}, APK_ARCH=$(apk --print-arch)" && exit 1 ;; \
  esac && \
  echo "BUILDPLATFORM=$BUILDPLATFORM, TARGETPLATFORM=$TARGETPLATFORM, TARGETARCH=$TARGETARCH"

WORKDIR /srv

# For installing Ansible
COPY stage1/requirements* /tmp

WORKDIR /tmp

SHELL ["/bin/ash", "-o", "pipefail", "-c"]

RUN set -eux; \
  \
  # The base image ships busybox 1.38.0-r9, which has CVE-2026-124747. Upgrade takes the fixed build
  # where the architecture has one (amd64 now), and does nothing where it does not yet (arm64).
  apk upgrade --no-cache busybox busybox-binsh ssl_client; \
  \
  # Alpine has the fix for CVE-2026-119586 (sqlite-libs r1) on amd64 but not yet on arm64, so an exact
  # pin cannot install on both. Pin 3.54.1-r1 once arm64 has it.
  apk add --no-cache \
  ca-certificates=20261020-r0 \
  curl=8.24.0-r0 \
  bash=5.3.9-r2 \
  jq=1.8.2-r0 \
  bind-tools=9.20.30-r1 \
  git=2.56.1-r0 \
  graphviz=12.2.1-r3 \
  python3=3.14.11-r0 \
  pre-commit=4.6.2-r0 \
  "sqlite-libs>=3.54.1-r0" \
  shellcheck=0.11.0-r2 \
  bash-completion=2.18.0-r0 \
  && \
  \
  # Every download retries on any error, so a dropped TLS stream does not fail the build. Each writes
  # to a file, because a retry cannot rewind data already piped into tar.
  # Install kubectl
  curl -fsSL --retry 5 --retry-all-errors https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl -o /usr/local/bin/kubectl && \
  chmod +x /usr/local/bin/kubectl && \
  kubectl version --client && \
  \
  # Install Helm - https://get.helm.sh/helm-v3.11.1-linux-arm64.tar.gz
  curl -fsSL --retry 5 --retry-all-errors https://get.helm.sh/helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz -o helm.tar.gz && \
  tar xzf helm.tar.gz && \
  rm helm.tar.gz && \
  mv linux-${TARGETARCH}/helm /usr/local/bin/helm && \
  chmod +x /usr/local/bin/helm && \
  rm -rf linux-${TARGETARCH} && \
  helm version && \
  \
  # Install OpenTofu from its pinned release archive.
  case "${TARGETARCH}" in \
  amd64) OPENTOFU_SHA256="${OPENTOFU_SHA256_AMD64}" ;; \
  arm64) OPENTOFU_SHA256="${OPENTOFU_SHA256_ARM64}" ;; \
  *) echo "unsupported arch for opentofu: ${TARGETARCH}" && exit 1 ;; \
  esac && \
  curl -fsSL --retry 5 --retry-all-errors "https://github.com/opentofu/opentofu/releases/download/v${OPENTOFU_VERSION}/tofu_${OPENTOFU_VERSION}_linux_${TARGETARCH}.zip" -o tofu.zip && \
  printf '%s  %s\n' "${OPENTOFU_SHA256}" tofu.zip | sha256sum -c - && \
  unzip -o tofu.zip tofu -d /usr/local/bin && \
  rm tofu.zip && \
  tofu version && \
  \
  # Install Ansible
  apk add --no-cache \
  openssh=10.6_p2-r0 \
  sshpass=1.10-r0 \
  g++=15.2.0-r9 \
  gcc=15.2.0-r9 \
  libffi-dev=3.8.3-r0 \
  python3-dev=3.14.11-r0 && \
  # Setup Python virtual environment
  python3 -m venv .venv && \
  . .venv/bin/activate && \
  # ensurepip ships pip 26.2.1, whose vendored certifi carries GHSA-6q48-6c7w-9gw2.
  pip install --no-cache-dir pip==26.3.1 && \
  # Install Python packages
  pip install --no-cache-dir -r /tmp/requirements-pip.txt && \
  ansible --version && \
  # Run Ansible Galaxy to install required collections
  ansible-galaxy install -r /tmp/requirements.yml && \
  \
  # oci-cli, used only by the stage0 capacity pre-check in scripts/oci-apply-retry.sh, which
  # needs a stateless API call OpenTofu cannot make.
  #
  # Its own venv, not the Ansible one: oci-cli caps PyYAML and cryptography (<=6.0.3 and <51 at
  # 3.99.0), so sharing a venv would silently downgrade those packages under Ansible. Nothing
  # here imports oci as a library, so a symlinked console script is all that is needed.
  # System python by absolute path because the Ansible venv is active at this point.
  /usr/bin/python3 -m venv /opt/oci-cli && \
  /opt/oci-cli/bin/pip install --no-cache-dir pip==26.3.1 && \
  /opt/oci-cli/bin/pip install --no-cache-dir oci-cli==${OCI_CLI_VERSION} && \
  ln -s /opt/oci-cli/bin/oci /usr/local/bin/oci && \
  oci --version && \
  \
  # Install Taskfile
  sh -c "$(curl --location https://taskfile.dev/install.sh)" -- -d -b /usr/local/bin v${TASKFILE_VERSION} && \
  \
  # Install trivy - https://github.com/aquasecurity/trivy/releases
  curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sh -s -- -b /usr/local/bin v${TRIVY_VERSION} && \
  \
  # Install TFLint from its pinned release archive.
  case "${TARGETARCH}" in \
  amd64) TFLINT_SHA256="${TFLINT_SHA256_AMD64}" ;; \
  arm64) TFLINT_SHA256="${TFLINT_SHA256_ARM64}" ;; \
  *) echo "unsupported arch for tflint: ${TARGETARCH}" && exit 1 ;; \
  esac && \
  TFLINT_ARCHIVE="tflint_linux_${TARGETARCH}.zip" && \
  TFLINT_BASE="https://github.com/terraform-linters/tflint/releases/download/${TFLINT_VERSION}" && \
  curl -fsSL --retry 5 --retry-all-errors "${TFLINT_BASE}/${TFLINT_ARCHIVE}" -o "${TFLINT_ARCHIVE}" && \
  printf '%s  %s\n' "${TFLINT_SHA256}" "${TFLINT_ARCHIVE}" | sha256sum -c - && \
  unzip -o "${TFLINT_ARCHIVE}" -d /usr/local/bin && \
  chmod +x /usr/local/bin/tflint && \
  rm "${TFLINT_ARCHIVE}" && \
  tflint --version && \
  \
  # Install bws (Bitwarden Secrets Manager CLI). Native musl build, so no gcompat needed.
  # https://github.com/bitwarden/sdk-sm/releases
  case "${TARGETARCH}" in \
  amd64) BWS_TARGET="x86_64-unknown-linux-musl" ;; \
  arm64) BWS_TARGET="aarch64-unknown-linux-musl" ;; \
  *) echo "unsupported arch for bws: ${TARGETARCH}" && exit 1 ;; \
  esac && \
  BWS_BASE="https://github.com/bitwarden/sdk-sm/releases/download/bws-v${BWS_VERSION}" && \
  curl -fsSL --retry 5 --retry-all-errors "${BWS_BASE}/bws-${BWS_TARGET}-${BWS_VERSION}.zip" -o bws.zip && \
  curl -fsSL --retry 5 --retry-all-errors "${BWS_BASE}/bws-sha256-checksums-${BWS_VERSION}.txt" -o bws-sums.txt && \
  grep "bws-${BWS_TARGET}-${BWS_VERSION}.zip" bws-sums.txt | awk '{print $1"  bws.zip"}' | sha256sum -c - && \
  unzip -o bws.zip -d /usr/local/bin && \
  chmod +x /usr/local/bin/bws && \
  rm bws.zip bws-sums.txt && \
  bws --version && \
  \
  # Cleanup
  rm -rf /var/cache/apk/* /usr/share/doc /usr/share/man/ /usr/share/info/* /var/cache/man/* /tmp/*

ENV PATH="/tmp/.venv/bin:$PATH"

WORKDIR /srv

COPY container/ /

COPY . .
