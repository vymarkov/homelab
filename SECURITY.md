# Security Policy

## Supported versions

Only the latest release on `master` receives security fixes.

## Reporting a vulnerability

Please do **not** open a public issue for a security problem.

Report it privately through GitHub's
[private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability):
open the repository's **Security** tab and choose **Report a vulnerability**.

Include, if you can:

- the affected file or component (Terraform module, Helm chart, Argo CD app, workflow, script);
- the steps or input that trigger the problem;
- the impact you expect.

This is a single-maintainer project, so responses are best-effort.

## Secrets

Do not paste secrets, age private keys, kubeconfigs or tokens into issues,
pull requests or reports. If a secret was exposed, report it through the
channel above so it can be rotated.
