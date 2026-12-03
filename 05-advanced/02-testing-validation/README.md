# Lesson 2: Testing & Validation

**Duration:** 60 minutes | **Level:** Advanced

## Table of Contents

- [Why Test Terraform?](#why-test-terraform)
- [Built-in Validation](#built-in-validation)
- [Linting with tflint](#linting-with-tflint)
- [Security Scanning](#security-scanning)
- [Plan Review](#plan-review)
- [Testing Strategies](#testing-strategies)
- [Tools Overview](#tools-overview)
- [Best Practices](#best-practices)
- [Summary](#summary)
- [Next Steps](#next-steps)

## Why Test Terraform?

- **Catch errors early** - Syntax, logic, and security issues
- **Prevent misconfigurations** - Avoid deploying broken infrastructure
- **Ensure compliance** - Meet security and regulatory requirements
- **Save costs** - Avoid expensive mistakes
- **Improve confidence** - Deploy with assurance

## Built-in Validation

### terraform validate
Checks configuration syntax and internal consistency.

```bash
terraform validate
```

### terraform fmt
Ensures consistent code formatting.

```bash
terraform fmt -check -recursive
```

### terraform plan
The most important validation - shows what will change.

```bash
terraform plan
```

## Linting with tflint

**tflint** is a Terraform linter that finds errors, deprecated syntax, and enforces best practices.

### Installation
```bash
# macOS
brew install tflint

# Linux
curl -s https://raw.githubusercontent.com/terraform-linters/tflint/master/install_linux.sh | bash
```

### Usage
```bash
tflint --init
tflint
```

tflint can check for:
- AWS provider specific issues
- Deprecated resource types
- Invalid instance types
- Naming conventions
- Missing required arguments

## Security Scanning

### Checkov
**Checkov** scans Terraform for security and compliance issues.

```bash
# Install
pip install checkov

# Scan
checkov -d .
```

### Trivy
**Trivy** is a security scanner from Aqua Security. It absorbed **tfsec**, an older Terraform scanner you will still see in tutorials, so its `config` mode runs the same checks. Trivy also scans container images and dependencies, so many teams already have it in CI.

```bash
# Install (see https://trivy.dev for other platforms)
brew install trivy

# Scan Terraform files in the current directory
trivy config .
```

Both tools check for:
- Unencrypted resources
- Open security groups (0.0.0.0/0)
- Missing logging
- Weak configurations
- Compliance violations (CIS, PCI-DSS, etc.)

## Plan Review

Always review `terraform plan` output carefully:

- Check resources being added/changed/destroyed
- Verify counts and values
- Look for unexpected replacements
- Ensure no sensitive data in plan
- Review in pull requests

## Testing Strategies

| Strategy | When to Use | Tools |
|----------|-------------|-------|
| **Static Analysis** | Every commit | terraform fmt, validate, tflint |
| **Security Scanning** | Every commit | checkov, trivy |
| **Unit Testing** | Every pull request | `terraform test` with `mock_provider` (see [m05-terraform-test lab](../../labs/m05-terraform-test/README.md)) |
| **Plan Review** | Pull requests | Manual review of plan output |
| **Integration Testing** | Before merge to main | terratest, kitchen-terraform |
| **End-to-End Testing** | In staging environment | Manual or automated tests |

**Note:** Full integration testing is advanced. For this course, focus on static analysis, plan review, and `terraform test` with mocked providers, which runs without AWS credentials or cost.

## Tools Overview

| Tool | Purpose | Free |
|------|---------|------|
| **terraform validate** | Syntax validation | Yes (built-in) |
| **terraform fmt** | Formatting | Yes (built-in) |
| **tflint** | Linting | Yes |
| **checkov** | Security/compliance | Yes |
| **trivy** | Security scanning (replaces tfsec) | Yes |
| **terraform test** | Unit and integration tests in HCL | Yes (built-in, 1.6+) |
| **terratest** | Integration testing (Go) | Yes |
| **terraform-compliance** | BDD testing | Yes |

## Best Practices

- Run `terraform fmt` and `validate` locally before pushing
- Use pre-commit hooks to automate checks
- Run security scans in CI/CD
- Always review plans in pull requests
- Block merges if checks fail
- Test in dev/staging before production
- Document exceptions if you must skip checks
- Keep scanning tools updated

### Pre-commit Hook Example
```yaml
repos:
  - repo: https://github.com/antonbabenko/pre-commit-terraform
    rev: v1.83.5
    hooks:
      - id: terraform_fmt
      - id: terraform_validate
      - id: terraform_tflint
      - id: terraform_checkov
```

## Summary

- **Validation** catches syntax and configuration errors
- **Linting** enforces best practices and catches issues
- **Security scanning** identifies vulnerabilities
- **Plan review** is critical before applying
- Use automated tools in CI/CD pipelines
- Prevention is better than remediation

## Next Steps

Learn about [CI/CD with Terraform](../03-cicd-with-terraform/README.md).
