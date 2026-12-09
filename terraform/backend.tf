terraform {
  # Partial backend configuration: the bucket name is not committed.
  # Copy backend.hcl.example to backend.hcl, put your own bucket name in it, then run:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "eks/terraform.tfstate"
    region       = "us-west-2"
    encrypt      = true # server-side encryption of the state object
    use_lockfile = true # S3-native state locking (Terraform >= 1.10), no DynamoDB table needed
  }
}
