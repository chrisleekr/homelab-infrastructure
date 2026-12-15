# Resolved before state can be read, so it must come from the environment, never from a resource.
variable "state_passphrase" {
  description = "Encrypts the state and plan files. Losing it makes the state and every backup unreadable."
  type        = string
  sensitive   = true
}

terraform {
  # Endpoint and keys are secrets, so they come from AWS_ENDPOINT_URL_S3, AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY.
  backend "s3" {
    bucket       = "homelab-tfstate"
    key          = "stage2/terraform.tfstate"
    region       = "auto"
    use_lockfile = true

    # The storage is S3-compatible but not AWS, so there is no STS, IAM or region to check against.
    use_path_style              = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
  }

  # State holds every secret passed to a resource, so it is encrypted before it leaves this machine.
  # Never rename these blocks: the names are recorded in the encrypted state.
  encryption {
    key_provider "pbkdf2" "state" {
      passphrase = var.state_passphrase
    }

    method "aes_gcm" "state" {
      keys = key_provider.pbkdf2.state
    }

    state {
      method   = method.aes_gcm.state
      enforced = true
    }

    plan {
      method   = method.aes_gcm.state
      enforced = true
    }
  }
}
