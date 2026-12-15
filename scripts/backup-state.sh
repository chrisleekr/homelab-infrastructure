#!/bin/bash
#
# Copies one stage's encrypted state to backups/ in the bucket and to this machine.
#
# The bucket keeps no old versions, so without these copies a damaged or deleted state is gone.
# It copies the stored object rather than using `tofu state pull`, which would write secrets in clear.

set -euo pipefail

STAGE="${1:-}"
if [[ "${STAGE}" != "stage0" && "${STAGE}" != "stage2" ]]; then
  echo "usage: $0 <stage0|stage2>" >&2
  exit 2
fi
: "${AWS_ENDPOINT_URL_S3:?}" "${AWS_ACCESS_KEY_ID:?}" "${AWS_SECRET_ACCESS_KEY:?}"

BUCKET_URL="${AWS_ENDPOINT_URL_S3%/}/homelab-tfstate"
NAME="${STAGE}/$(date -u '+%Y%m%dT%H%M%SZ')-${RANDOM}${RANDOM}.tfstate"
LOCAL="${HOME}/tfstate-backup/${NAME}"

# Credentials go through stdin, because command-line arguments are visible in the process list.
# Bounded, because Task waits for a deferred backup and a stalled transfer would hang the apply.
s3() {
  printf 'user = "%s:%s"\n' "${AWS_ACCESS_KEY_ID}" "${AWS_SECRET_ACCESS_KEY}" |
    curl --config - --fail --silent --show-error --connect-timeout 10 --max-time 300 --aws-sigv4 "aws:amz:auto:s3" "$@"
}

umask 077
mkdir -p "$(dirname "${LOCAL}")"
# Task ignores the exit status of a deferred command, so a failed backup has to be loud.
finish() {
  local status=$?
  rm -f "${LOCAL}.partial"
  ((status == 0)) || echo "==> BACKUP FAILED: ${STAGE} state was not fully copied, rerun task ${STAGE}:opentofu:backup" >&2
}
trap finish EXIT
s3 --output "${LOCAL}.partial" "${BUCKET_URL}/${STAGE}/terraform.tfstate"

if ! jq -e '.encrypted_data | strings | length > 0' "${LOCAL}.partial" >/dev/null; then
  echo "state for ${STAGE} is not encrypted, refusing to copy it" >&2
  exit 1
fi

mv "${LOCAL}.partial" "${LOCAL}"
s3 --upload-file "${LOCAL}" "${BUCKET_URL}/backups/${NAME}"
echo "==> state backed up to ${LOCAL} and backups/${NAME}"
