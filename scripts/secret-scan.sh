#!/usr/bin/env bash
# Scans this repository's whole git history for secrets with gitleaks (STD-IAM-001 §5, ISMS-005 T5).
# The same file in every repository in the ISMS scope, run by .github/workflows/secret-scan.yml.
#
# gitleaks is downloaded at a pinned release and checked against the SHA-256 that release publishes
# (gitleaks_<version>_checksums.txt), copied here, so a changed download fails the run. Findings are
# redacted: the repositories and their CI logs are public, so a log never prints the secret it found.
#
# A finding that is not a secret, such as a key made for the tests or a documented example, is allowed
# in .gitleaks.toml, by path and with the reason beside it, never by turning a rule off for the whole
# repository. A real secret is revoked first, then removed.
set -euo pipefail

version=8.30.1
sha256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/gitleaks.tar.gz" \
	"https://github.com/gitleaks/gitleaks/releases/download/v${version}/gitleaks_${version}_linux_x64.tar.gz"
echo "${sha256}  ${work}/gitleaks.tar.gz" | sha256sum -c --quiet -
tar -xzf "$work/gitleaks.tar.gz" -C "$work" gitleaks

# git mode reads every commit reachable from the checkout, which fetches the whole history. The
# configuration is the repository's .gitleaks.toml, which extends gitleaks's default rules.
"$work/gitleaks" git --config .gitleaks.toml --redact --no-banner --exit-code 1 --verbose .
