# Secrets Management with SOPS and age

This project uses [SOPS](https://github.com/getsops/sops) with [age](https://github.com/FiloSottile/age) encryption to manage sensitive values in `terraform.tfvars`.

## Local Setup

1. **Install SOPS and age:**
   ```bash
   # Using devbox (recommended)
   devbox shell

   # Or via nix-shell
   nix-shell -p sops age

   # Or via Homebrew (macOS)
   brew install sops age
   ```

2. **Generate an age key (first-time setup):**
   ```bash
   mkdir -p ~/.config/sops/age
   age-keygen -o ~/.config/sops/age/keys.txt
   ```
   Save the public key displayed - you'll need it for `.sops.yaml`.

3. **Decrypt secrets for local development:**
   ```bash
   # Decrypt with sops directly (the helper script was removed in #124)
   sops -d terraform.tfvars.enc > terraform.tfvars
   ```

4. **Edit encrypted secrets:**
   ```bash
   sops terraform.tfvars.enc
   ```

## GitHub Actions Setup

To use SOPS in GitHub Actions workflows:

1. **Store the age private key as a GitHub secret:**
   - Go to your repository → Settings → Secrets and variables → Actions
   - Create a new secret named `SOPS_AGE_KEY`
   - Paste the contents of `~/.config/sops/age/keys.txt` (the full file including the comment and private key)

2. **Add SOPS decryption to your workflow:**
   ```yaml
   name: Terraform

   on:
     push:
       branches: [master]
     pull_request:
       branches: [master]

   jobs:
     terraform:
       runs-on: ubuntu-latest
       
       steps:
         - name: Checkout
           uses: actions/checkout@v4

         - name: Install devbox
           uses: jetify-com/devbox-install-action@v0.12.0
           with:
             enable-cache: true

         - name: Decrypt secrets
           env:
             SOPS_AGE_KEY: ${{ secrets.SOPS_AGE_KEY }}
           run: |
             devbox run -- sops -d terraform/terraform.tfvars.enc > terraform/terraform.tfvars

         - name: Terraform Init
           run: devbox run -- terraform -chdir=<deployment-root> init

         - name: Terraform Plan
           run: devbox run -- terraform -chdir=<deployment-root> plan
   ```

3. **Alternative: Use the SOPS GitHub Action:**
   ```yaml
   - name: Decrypt secrets
     uses: mozilla/sops-action@v1
     with:
       age-secret-key: ${{ secrets.SOPS_AGE_KEY }}
       file: terraform/terraform.tfvars.enc
       output-file: terraform/terraform.tfvars
   ```

## .sops.yaml Configuration

Create a `.sops.yaml` file in the repository root:

```yaml
creation_rules:
  - path_regex: terraform/terraform\.tfvars\.enc$
    age: >-
      age1xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
```

Replace the `age1...` public key with your actual age public key.

## Security Notes

- **Never commit** the decrypted `terraform.tfvars` file
- Add `terraform/terraform.tfvars` to `.gitignore`
- The encrypted file `terraform.tfvars.enc` is safe to commit
- Rotate the age key periodically and update GitHub secrets accordingly
