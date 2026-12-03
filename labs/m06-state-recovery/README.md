# Lab: State Surgery, Recovery & Drift

**Module:** 6 | **Lesson:** 3–4 | **Time:** 45–60 minutes | **Cost:** $0

## Goal

Practise the state operations you hope never to need in production — in a sandbox where nothing can go wrong. You will back up state, "accidentally" remove a resource from state and recover it two different ways, simulate drift and detect it the way a scheduled CI job would, and rename a resource with `terraform state mv` and with a `moved` block.

The lab uses only the `random`, `local`, and built-in `terraform_data` providers with the **local backend**. It needs **no AWS credentials** and creates nothing in the cloud.

Related lessons:

- [Lesson 3: State Surgery & Disaster Recovery](../../06-advanced-language-ops/03-state-surgery-and-recovery/README.md)
- [Lesson 4: Drift Detection & Reconciliation](../../06-advanced-language-ops/04-drift-detection/README.md)

## What you will learn

- How to take a state backup with `terraform state pull` and what `serial` and `lineage` mean
- How to recover from an accidental `terraform state rm` with an `import` block or with `terraform state push`
- Why `state push` refuses older or unrelated state, and what `-force` overrides
- How to detect drift with `terraform plan -refresh-only -detailed-exitcode`
- The difference between accepting drift (`apply -refresh-only`) and reverting it (`apply`)
- How `terraform state mv` compares with a `moved` block

## Before you start

- Terraform 1.11+ installed (verified on 1.17)
- `jq` installed (used to inspect state JSON)
- No AWS account needed

## Files

| File | Purpose |
|------|---------|
| `versions.tf` | Terraform, `random`, and `local` provider constraints |
| `main.tf` | `random_id.suffix`, `terraform_data.web`, and `local_file.app_config` |
| `variables.tf` | `app_name` and `environment` |
| `outputs.tf` | Suffix, import ID, resource ID, and file path |
| `.terraform.lock.hcl` | Pinned provider versions |

During the lab you will create `backup.tfstate`, `recover.tf`, `moved.tf`, and the `generated/` directory. None of them are committed.

## Run it

```bash
cd labs/m06-state-recovery
terraform init
terraform apply
```

## Expected output

```text
Apply complete! Resources: 3 added, 0 changed, 0 destroyed.

Outputs:

config_path = "./generated/app.conf"
suffix_b64_url = "YMdm0w"
suffix_hex = "60c766d3"
web_id = "ebcb2926-d754-5e86-71b8-487ff1249d77"
```

Your random values will differ. Note your `suffix_hex`: every recovery step below must end with the **same** value. If it changes, Terraform created a new object instead of recovering the old one.

```bash
cat generated/app.conf
terraform state list
```

```text
local_file.app_config
random_id.suffix
terraform_data.web
```

---

## Exercise 1: Back up state before touching it

The first rule of state surgery: **take a backup you control**.

```bash
terraform state pull > backup.tfstate
jq '{version, terraform_version, serial, lineage}' backup.tfstate
```

```text
{
  "version": 4,
  "terraform_version": "1.17.1",
  "serial": 4,
  "lineage": "f8257d7e-8b26-3eed-be62-e5ee3716b7d3"
}
```

- **`serial`** increases every time state is written.
- **`lineage`** is a UUID assigned when the state was first created. It never changes for the life of that state.

`terraform state pull` works the same for every backend, so the habit carries straight over to S3.

Also record the import ID of the random suffix — you will need it in a moment:

```bash
SUFFIX_ID=$(terraform output -raw suffix_b64_url)
echo "$SUFFIX_ID"
```

---

## Exercise 2: Recover from an accidental `state rm`

### Break it

```bash
terraform state rm random_id.suffix
terraform state list
ls terraform.tfstate*
```

```text
Removed random_id.suffix
Successfully removed 1 resource instance(s).
local_file.app_config
terraform_data.web
terraform.tfstate  terraform.tfstate.1796276767.backup
```

`state rm` only edits state — the "real" object still exists. Notice the timestamped `terraform.tfstate.<unix-time>.backup` file: with the local backend, every `state rm` / `state mv` writes one automatically. Remote backends such as S3 do **not** write this file (S3 versioning keeps history only if you enabled it), which is why you take your own backup first.

Now look at the plan:

```bash
terraform plan
```

```text
  # random_id.suffix will be created
  ...
  # terraform_data.web will be updated in-place
  ~ resource "terraform_data" "web" {
      ~ input  = {
          ~ name        = "state-lab-60c766d3" -> (known after apply)
...
Plan: 1 to add, 1 to change, 0 to destroy.
```

Terraform has forgotten the suffix and wants to generate a **new** one, which would ripple into `terraform_data.web`. **Do not apply.** In real life this is the moment an S3 bucket name or a database identifier would change.

### Recovery A: declarative `import` block (preferred)

Create a temporary `recover.tf`:

```bash
cat > recover.tf <<EOF
import {
  to = random_id.suffix
  id = "${SUFFIX_ID}"
}
EOF

terraform plan
```

```text
  # random_id.suffix will be imported
    resource "random_id" "suffix" {
        b64_std     = "YMdm0w=="
        b64_url     = "YMdm0w"
        byte_length = 4
        ...
    }

Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.
```

This is exactly what you want: **1 to import, 0 to change**. Apply it, then delete the import block — it has done its job.

```bash
terraform apply
rm recover.tf
terraform plan -detailed-exitcode; echo "exit code: $?"
```

```text
Apply complete! Resources: 1 imported, 0 added, 0 changed, 0 destroyed.
...
No changes. Your infrastructure matches the configuration.
...
exit code: 0
```

Check that `terraform output suffix_hex` shows the original value.

### Recovery B: restore the backup with `state push`

Import is not always possible (for example, `terraform_data` and `local_file` do not support import). The fallback is to restore the backup you took in Exercise 1.

Break it again, this time on a resource that cannot be imported:

```bash
terraform state rm terraform_data.web
terraform state pull | jq .serial
terraform state push backup.tfstate
```

```text
Removed terraform_data.web
Successfully removed 1 resource instance(s).
7
Failed to write state: cannot import state with serial 4 over newer state with serial 7
```

Terraform refuses: your backup (serial 4) is **older** than the current state (serial 7). This safety check exists so you cannot silently overwrite a teammate's newer changes. Here you know the backup is what you want — the only changes since then are the ones you are undoing — so take a fresh safety copy and force it:

```bash
terraform state pull > before-restore.tfstate
terraform state push -force backup.tfstate
terraform state list
terraform plan -detailed-exitcode; echo "exit code: $?"
```

```text
local_file.app_config
random_id.suffix
terraform_data.web
...
No changes. Your infrastructure matches the configuration.
...
exit code: 0
```

### Bonus: the lineage check

`-force` skips the serial check. Try pushing a state with a different lineage **without** `-force`:

```bash
jq '.lineage = "00000000-0000-0000-0000-000000000000"' backup.tfstate > wrong-lineage.tfstate
terraform state push wrong-lineage.tfstate
rm wrong-lineage.tfstate before-restore.tfstate
```

```text
Failed to write state: cannot import state with lineage "00000000-0000-0000-0000-000000000000" over unrelated state with lineage "f8257d7e-..."
```

A lineage mismatch means "this backup belongs to a different project or environment". `-force` would skip that check too, which is exactly how people overwrite production state with a dev file. Treat `-force` as a last resort, and only after reading the file you are about to push.

---

## Exercise 3: Detect and reconcile drift

### Simulate drift

Edit the managed file by hand, as if someone changed a setting in the console:

```bash
echo 'debug = true' >> generated/app.conf
```

### Detect it like a CI job

```bash
terraform plan -refresh-only -detailed-exitcode; echo "exit code: $?"
```

```text
Note: Objects have changed outside of Terraform

Terraform detected the following changes made outside of Terraform since the
last "terraform apply" which may have affected this plan:

  # local_file.app_config has been deleted
  - resource "local_file" "app_config" {
      - content              = <<-EOT
            app_name    = state-lab
            ...
        EOT -> null
      ...
    }


This is a refresh-only plan, so Terraform will not take any actions to undo
these.
...
exit code: 2
```

Exit code **2** means "there are differences" — a scheduled workflow uses exactly this to raise an alert (see Lesson 4).

> **What actually happens with `local_file`:** the file was *edited*, but Terraform reports it as **deleted**. When the `local` provider refreshes, it hashes the file on disk and compares it with the hash in state. If they differ, the provider treats the original object as gone and drops it from state. It never shows you a field-by-field diff of the content. Most AWS resources behave differently: an edited security group or tag shows up as `~ update in-place` with the changed attributes. Always read the refresh output carefully — "deleted" does not always mean the object disappeared.

A normal plan shows how Terraform would put things back:

```bash
terraform plan -detailed-exitcode; echo "exit code: $?"
```

```text
  # local_file.app_config will be created
  + resource "local_file" "app_config" {
...
Plan: 1 to add, 0 to change, 0 to destroy.
...
exit code: 2
```

### Option 1: accept reality into state (`apply -refresh-only`)

```bash
terraform apply -refresh-only
terraform state list
```

Type `yes`. `local_file.app_config` is no longer in state and the `config_path` output is now `null`. State matches reality — but the **configuration** still declares the file, so the next normal plan still shows `1 to add`. Accepting drift only updates state; to keep a change you must also change the code. With `local_file` there is no way to "keep" the hand edit, because `content` comes from configuration.

### Option 2: revert reality to the code (`apply`)

```bash
terraform apply
cat generated/app.conf
terraform plan -detailed-exitcode; echo "exit code: $?"
```

```text
local_file.app_config: Creating...
local_file.app_config: Creation complete after 0s [id=ac4e8000...]

Apply complete! Resources: 1 added, 0 changed, 0 destroyed.
...
exit code: 0
```

The `debug = true` line is gone and the file matches the configuration again. `local_file` overwrote the existing file in place, so there is no "destroy" step.

---

## Exercise 4: Rename with `state mv` vs a `moved` block

### Imperative: `terraform state mv`

Preview, then move:

```bash
terraform state pull > backup.tfstate
terraform state mv -dry-run terraform_data.web terraform_data.frontend
terraform state mv terraform_data.web terraform_data.frontend
terraform plan
```

```text
Would move "terraform_data.web" to "terraform_data.frontend"
Move "terraform_data.web" to "terraform_data.frontend"
Successfully moved 1 object(s).
...
  # terraform_data.frontend will be destroyed
  ...
  # terraform_data.web will be created
  ...
Plan: 2 to add, 0 to change, 2 to destroy.
```

State and configuration now disagree, so the plan wants to destroy and recreate — and because `local_file.app_config` embeds the ID, it gets replaced too. This is the main weakness of `state mv`: state changes **immediately**, before any code review, and the code change has to follow separately.

Finish the rename in code. In `main.tf` rename the resource and the reference, and update `outputs.tf`:

```bash
sed -i.orig 's/terraform_data\.web/terraform_data.frontend/; s/"terraform_data" "web"/"terraform_data" "frontend"/' main.tf outputs.tf
terraform plan
```

`sed -i.orig` works with both GNU and macOS `sed` and keeps the original files as `*.orig`; you can also edit the files by hand. The plan is now clean:

```text
No changes. Your infrastructure matches the configuration.
```

### Declarative: a `moved` block

Now rename `frontend` to `app` the way you would in a pull request:

```bash
sed -i.tmp 's/terraform_data\.frontend/terraform_data.app/; s/"terraform_data" "frontend"/"terraform_data" "app"/' main.tf outputs.tf

cat > moved.tf <<'EOF'
moved {
  from = terraform_data.frontend
  to   = terraform_data.app
}
EOF

terraform plan
```

```text
  # terraform_data.frontend has moved to terraform_data.app
    resource "terraform_data" "app" {
        id     = "ebcb2926-d754-5e86-71b8-487ff1249d77"
        # (2 unchanged attributes hidden)
    }

Plan: 0 to add, 0 to change, 0 to destroy.
```

```bash
terraform apply
terraform state list
```

```text
local_file.app_config
random_id.suffix
terraform_data.app
```

| | `terraform state mv` | `moved` block |
|---|---|---|
| When state changes | Immediately, on your machine | At `apply`, after review |
| Visible in a PR | No | Yes — plan shows `has moved to` |
| Works for every workspace/environment | You repeat it for each one | Automatically, on each apply |
| Shared modules | Every caller must run it | Ships with the module |
| Good for | One-off fixes, emergencies, cross-state moves | Normal refactoring |

---

## Break it (challenge)

1. Take a fresh backup (`terraform state pull > backup.tfstate`), then delete `terraform.tfstate` entirely. Run `terraform plan` and predict what it proposes before reading it. Restore with `terraform state push backup.tfstate`. Why is `-force` **not** needed this time?
2. Delete `generated/app.conf` instead of editing it. Is the refresh-only output any different from the edit case?
3. Add `lifecycle { ignore_changes = [content] }` to `local_file.app_config`, edit the file, and run a refresh-only plan. Does `ignore_changes` hide this kind of drift? (Hint: think about what the provider did to state during refresh.)

<details>
<summary>Answers (verified on Terraform 1.17)</summary>

1. The plan proposes creating all three resources, because Terraform has no record of them. `state push` succeeds without `-force` because there is no existing state to compare serial or lineage against.
2. No. Both an edited and a deleted file are reported as `local_file.app_config has been deleted`, because the provider only checks whether a file with the expected hash exists.
3. No. The refresh still reports `has been deleted` and the normal plan still shows `1 to add`. `ignore_changes` only suppresses *updates* to arguments of an object that is still in state; here the provider removed the object from state during refresh, so there is nothing left to ignore changes on. If you run `terraform destroy` while the file is in this state, Terraform does not delete it — it no longer tracks it — so the cleanup step removes `generated/` by hand.

</details>

---

## Cleanup

```bash
terraform destroy
terraform state list   # should print nothing

# Remove lab artefacts and restore the original files
rm -rf generated backup.tfstate moved.tf recover.tf terraform.tfstate* ./*.tmp
mv main.tf.orig main.tf
mv outputs.tf.orig outputs.tf
rm -rf .terraform
```

`terraform destroy` deletes `generated/app.conf` but leaves the empty `generated/` directory, hence the `rm -rf`. If you edited the files by hand instead of with `sed -i.orig`, use `git checkout -- main.tf outputs.tf`.

## Troubleshooting

| Symptom | Fix |
|---------|-----|
| `cannot import state with serial X over newer state with serial Y` | The file you are pushing is older than current state. Confirm it is the right backup, take a fresh `state pull`, then use `-force` |
| `cannot import state with lineage ... over unrelated state` | You are pushing state from a different project or environment. Stop and check the file |
| `Resource already managed by Terraform` on import | The address is already in state; run `terraform state list` — maybe it was restored already |
| `resource terraform_data doesn't support import` | Use Recovery B (`state push`) for resources without import support |
| Plan still wants to replace after `state mv` | Configuration still uses the old address; update every reference in `.tf` files |
| `suffix_hex` changed | A new random ID was created instead of recovered; restore `backup.tfstate` with `state push -force` |

## Next

Continue to [Lesson 5: Ephemeral Values & Write-only Arguments](../../06-advanced-language-ops/05-ephemeral-values/README.md).
