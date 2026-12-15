# State backend

State is stored remotely on S3-compatible object storage and encrypted by OpenTofu before upload, so the storage provider only holds ciphertext.

## Setup

1. Create a private bucket named `homelab-tfstate` and an access key limited to that bucket.
2. Store the endpoint, the access key and a generated passphrase of at least 32 characters as secrets, see [Bitwarden secrets](bitwarden-secrets.md).
3. Keep a second copy of the passphrase somewhere else. Without it the state and every backup are unreadable.
4. Run `task stage2:opentofu:init` in the container.

An empty bucket does not fail: the plan proposes creating everything. Never apply such a plan against a running cluster.

## Backups

Every apply task also keeps an encrypted copy of the state. To take one by hand, run `task stage2:opentofu:backup`. To restore, stop all other runs, upload a copy over the live state, then check that the plan shows no unexpected changes. `tofu state push` rejects encrypted files, so upload the object directly in the container shell, with `STAGE` and `COPY` set to the stage and the file to restore:

```bash
printf 'user = "%s:%s"\n' "$AWS_ACCESS_KEY_ID" "$AWS_SECRET_ACCESS_KEY" | curl --config - --fail --silent --show-error --aws-sigv4 "aws:amz:auto:s3" --upload-file "$COPY" "${AWS_ENDPOINT_URL_S3%/}/homelab-tfstate/$STAGE/terraform.tfstate"
```

## Stuck lock

An interrupted run can leave the state locked. Make sure nothing else is running, then run this in the stage directory with the ID from the error:

```bash
tofu force-unlock <ID>
```

## Changing the passphrase

Use a `fallback` block so OpenTofu can read the old state while writing the new one, see [key and method rollover](https://opentofu.org/docs/language/state/encryption/#key-and-method-rollover). Keep the old passphrase for as long as you keep backups made with it, because they stay encrypted with it.

## State could not be saved

When an apply cannot reach the storage, OpenTofu leaves the newest state in `errored.tfstate` in the stage directory. Do not delete it or apply again. The file is encrypted, so `tofu state push` rejects it: restore it like a backup once the storage is reachable, clear the lock, and check the plan.
