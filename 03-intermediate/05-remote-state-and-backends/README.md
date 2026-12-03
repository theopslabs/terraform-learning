# Lesson 5: Remote State & Backends

**Duration:** 90 minutes | **Level:** Intermediate

## Table of Contents

- [What is a Backend?](#what-is-a-backend)
- [Local vs Remote Backends](#local-vs-remote-backends)
- [Backend Configuration](#backend-configuration)
- [S3 Backend with Native Locking](#s3-backend-with-native-locking)
- [Partial Backend Configuration](#partial-backend-configuration)
- [State Migration](#state-migration)
- [Backend Best Practices](#backend-best-practices)
- [Hands-On: Setting Up Remote State](#hands-on-setting-up-remote-state)
- [Summary](#summary)
- [Module 3 Wrap-up](#module-3-wrap-up)
- [Next Steps](#next-steps)

## What is a Backend?

A **backend** defines where Terraform stores its state file. It also determines if operations are performed locally or remotely.

By default, Terraform uses the **local backend** (stores `terraform.tfstate` on disk).

## Local vs Remote Backends

| Feature | **Local Backend** | **Remote Backend** |
|---------|-------------------|-------------------|
| **State Location** | Local disk | Remote (S3, Azure, G3, Terraform Cloud) |
| **Collaboration** | Not possible safely | Multiple team members can work together |
| **State Locking** | No | Yes (with supported backends) |
| **Encryption** | Manual | Built-in encryption at rest/in transit |
| **Versioning** | Manual | Often automatic (S3 versioning) |
| **Backup** | Manual | Automatic with backend features |
| **Use Case** | Learning, personal projects | Teams, production environments |

## Backend Configuration

Configure backend in the `terraform` block:

```hcl
terraform {
  backend "s3" {
    bucket         = "my-terraform-state-bucket"
    key            = "path/to/terraform.tfstate"
    region         = "us-east-1"
    use_lockfile   = true
    encrypt        = true
  }
}
```

After changing backend configuration, run `terraform init` to migrate/reconfigure.

## S3 Backend with Native Locking

**Amazon S3** is commonly used to store Terraform state files. Since Terraform 1.10, the S3 backend can also **lock state by itself**: set `use_lockfile = true` and Terraform creates a small `<key>.tflock` object next to the state file while a run is in progress. S3 conditional writes guarantee that only one run can create that object, so a second `plan` or `apply` waits or fails with a lock error instead of corrupting state.

### Required Resources

1. **S3 Bucket** - Stores the state file and the lock file (with versioning, encryption, and public access blocked)

That's it: no second service to create, pay for, or grant permissions on.

### How a Locked Run Works

1. Terraform writes `dev/terraform.tfstate.tflock` (fails if it already exists)
2. Terraform reads the state, plans, and applies
3. Terraform writes the new `dev/terraform.tfstate`
4. Terraform deletes the `.tflock` object

If a run crashes between steps 1 and 4, the lock stays behind. Confirm no one else is running Terraform, then run `terraform force-unlock <LOCK_ID>` with the ID shown in the error.

### Legacy: DynamoDB Locking

Before Terraform 1.10, locking with S3 required a separate DynamoDB table (partition key `LockID`, type String) configured with `dynamodb_table = "..."`. You will still see this in many existing codebases and older tutorials. HashiCorp has deprecated the `dynamodb_table` argument, so new projects should use `use_lockfile`.

To migrate an existing backend: add `use_lockfile = true` alongside `dynamodb_table` (Terraform then takes both locks), run `terraform init -reconfigure`, and once every pipeline uses the new config, remove `dynamodb_table` and delete the table.

## Partial Backend Configuration

You can leave some backend values empty and provide them via command line or a backend config file. This is useful for different environments.

### Method 1: Backend config file
Create `backend.hcl`:
```hcl
bucket         = "my-terraform-state-bucket"
key            = "dev/terraform.tfstate"
region         = "us-east-1"
use_lockfile   = true
encrypt        = true
```

In `main.tf`:
```hcl
terraform {
  backend "s3" {}
}
```

Initialize with:
```bash
terraform init -backend-config=backend.hcl
```

### Method 2: Command line
```bash
terraform init \
  -backend-config="bucket=my-bucket" \
  -backend-config="key=prod/terraform.tfstate" \
  -backend-config="region=us-east-1" \
  -backend-config="use_lockfile=true"
```

## State Migration

When switching from local to remote backend, Terraform will prompt to migrate state.

```bash
# After adding backend block
terraform init
```

Terraform will ask: "Do you want to copy existing state to the new backend?" - Answer `yes`.

## Backend Best Practices

- **Enable S3 versioning** - Recover from accidental state corruption/deletion
- **Enable S3 encryption** - Encrypt state at rest
- **Enable state locking** - Set `use_lockfile = true` to prevent concurrent operations
- **Use separate state files per environment** - Different keys for dev/staging/prod
- **Restrict S3 bucket access** - Use IAM policies with least privilege
- **Enable S3 bucket logging** - Audit access
- **Block public access** - Keep state bucket private
- **Use MFA delete** - Extra protection for critical environments
- **Don't use workspaces with complex backends** - Separate keys often clearer
- **Backup state** - S3 versioning provides this

## Hands-On: Setting Up Remote State

> **Important:** This creates a real S3 bucket. Storage for a few small state files costs well under $0.10/day, but always destroy when done!

### Step 1: Create backend infrastructure first

Create a separate configuration to create the S3 bucket for state.

```bash
mkdir -p ~/terraform-learning/module3-backend-setup
cd ~/terraform-learning/module3-backend-setup
```

Create `backend-infra.tf`:
```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
}

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "terraform_state" {
  bucket = "terraform-state-bucket-${random_id.bucket_suffix.hex}"
  
  tags = {
    Name        = "Terraform State Bucket"
    Environment = "Management"
  }
}

resource "aws_s3_bucket_versioning" "terraform_state_versioning" {
  bucket = aws_s3_bucket.terraform_state.id
  
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state_encryption" {
  bucket = aws_s3_bucket.terraform_state.id
  
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "public_access_block" {
  bucket = aws_s3_bucket.terraform_state.id
  
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "s3_bucket_name" {
  value = aws_s3_bucket.terraform_state.bucket
}
```

### Step 2: Create the backend infrastructure

```bash
terraform init
terraform plan
terraform apply
# Type yes
```

Save the bucket name from the outputs.

### Step 3: Create a configuration using remote backend

```bash
mkdir -p ~/terraform-learning/module3-backend-demo
cd ~/terraform-learning/module3-backend-demo
```

Create `main.tf`:
```hcl
terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.0"
    }
  }
  
  backend "s3" {
    bucket         = "terraform-state-bucket-REPLACE_WITH_YOUR_BUCKET_NAME"
    key            = "dev/terraform.tfstate"
    region         = "us-east-1"
    use_lockfile   = true
    encrypt        = true
  }
}

provider "aws" {
  region = "us-east-1"
}

resource "aws_s3_bucket" "demo" {
  bucket = "remote-state-demo-bucket-${random_id.suffix.hex}"
  
  tags = {
    Name = "Remote State Demo"
  }
}

resource "random_id" "suffix" {
  byte_length = 4
}

output "bucket_name" {
  value = aws_s3_bucket.demo.bucket
}
```

Replace the bucket name with the actual bucket name from step 2.

### Step 4: Initialize with remote backend

```bash
terraform init
```

If you had local state, it would ask to migrate. Since it's a new project, it will just initialize.

### Step 5: Apply

```bash
terraform apply
# Type yes
```

Now your state is stored in S3! You can verify in the AWS Console. While `apply` is waiting for you to type `yes`, look in the bucket: you will see `dev/terraform.tfstate.tflock`, the lock file. It disappears when the run finishes.

### Step 6: Clean up

```bash
# Destroy the demo resources
terraform destroy
# Type yes

# Clean up backend infrastructure
cd ~/terraform-learning/module3-backend-setup
terraform destroy
# Type yes

# Remove directories
rm -rf ~/terraform-learning/module3-backend-demo ~/terraform-learning/module3-backend-setup
rm -rf .terraform terraform.tfstate* .terraform.lock.hcl
```

> **⚠️ Cost Warning:** A small state bucket costs almost nothing, but always destroy! If `terraform destroy` fails because the bucket is not empty, delete the object versions in the console first (versioning keeps old copies of the state).

## Summary

- **Backends** define where Terraform stores state
- **Remote backends** enable collaboration with locking and security
- **S3 with `use_lockfile = true`** is the standard AWS solution for remote state (DynamoDB locking is legacy)
- **Enable versioning and encryption** on S3 for state safety
- **State locking** prevents concurrent modifications
- **Partial configuration** allows flexible backend setup
- **Always migrate state carefully** when changing backends

## Module 3 Wrap-up

Congratulations! You've completed Module 3: Intermediate Concepts. You now know:

✅ Modules - creating reusable, composable infrastructure  
✅ Workspaces - managing multiple environments with same code  
✅ Functions and expressions - writing dynamic, flexible configurations  
✅ Terraform CLI deep dive - import, replace, graph, console, and more  
✅ Remote state and backends - collaborative, secure state management  

## Next Steps

Time for the AWS-specific deep dive! Move on to [Module 4: AWS-Specific Deep Dive](../../04-aws-deep-dive/README.md) where you'll build real-world AWS infrastructure including VPCs, EC2, S3, RDS, Load Balancers, and Auto Scaling Groups!
