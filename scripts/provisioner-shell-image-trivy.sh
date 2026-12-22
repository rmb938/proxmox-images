#!/bin/bash

set -exuo pipefail

# Remove fwup keys, we don't need these anyway.
sudo rm -rf /var/lib/fwupd/pki/*

# CIS 7.1.2: useradd/usermod in image roles (after rmb938.bootstrap) rewrite
# /etc/passwd- as 0644. Done here, before the trivy and CIS scans run.
sudo chmod 0600 /etc/passwd-

# Trivy for scanning for Vulns, installing manually in /tmp so it isn't left around.
# TODO: Not doing '--exit-code 1' on the trivy binary because it detects old kernel versions and fails https://github.com/aquasecurity/trivy/issues/3764.
#    Old kernels are now purged by rmb938.bootstrap after its first-upgrade reboot, so this may be possible now.
# Skipping /dev, /proc, /sys, /run, /var/run, /tmp because they are memory fs, skipping /var/cache/apt & /var/lib/apt/lists since there is no point scanning apt cache's.
# Skipping /etc/ssh/ssh_host_*_key since it's suppose to exist anyway.

# Free the downloaded .debs before Trivy's DBs (~1 GB vuln DB, plus the ~1 GB Java DB
# when the image has jars) land on the root disk (the elasticsearch image's ES + Kibana
# debs alone are ~1 GB). The cleanup script cleans again.
sudo apt clean
df -h /

# Download, check against a pinned sha256, and install. Trivy's releases were compromised
# in March 2026 (GHSA-69fq-xp46-6x23), so never run an unchecked download. To bump: take the
# tarball's line from the release's trivy_<version>_checksums.txt, after checking the
# tarball's provenance on the desktop with
#   gh attestation verify trivy_<version>_Linux-64bit.tar.gz -R aquasecurity/trivy
TRIVY_VERSION="0.77.0"
TRIVY_SHA256="c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6"
mkdir -p /tmp/trivy
curl -fL -o /tmp/trivy.tar.gz "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz"
echo "${TRIVY_SHA256}  /tmp/trivy.tar.gz" | sha256sum --check --strict
tar -xzvf /tmp/trivy.tar.gz -C /tmp/trivy

# Run, saving JSON so the table and the summary come from the same scan. 'rootfs', not 'fs':
# 'fs' only reads lock files, so it skips installed Go binaries (bao, consul, ...) and jars.
# Hiding dpkg's *.md5sums: Trivy drops any Go binary/jar a dpkg package owns (it assumes the OS
# scan covers it), which silently hid /usr/bin/bao from the openbao .deb. OS packages still come
# from /var/lib/dpkg/status. Cost: Ubuntu-packaged binaries (e.g. prometheus-node-exporter) are
# scanned too and may show CVEs Ubuntu already patched.
# Skipping /usr/lib/python3/dist-packages: Ubuntu's python3-* debs install there and the OS scan
# covers them; Trivy's upstream-version match ignores Ubuntu's backported fixes (false positives).
# pip (/usr/local/lib/python3.*/dist-packages) and venvs (/opt/...) are still scanned. Gap: a
# non-Ubuntu .deb (or anything outside dpkg) putting Python modules here would go unscanned.
sudo /tmp/trivy/trivy rootfs --timeout 15m --skip-files '/etc/ssh/ssh_host_*_key' --skip-dirs /dev --skip-dirs /proc \
  --skip-dirs /sys --skip-dirs /run --skip-dirs /var/run --skip-dirs /tmp --skip-dirs /var/cache/apt \
  --skip-files /etc/ssl/private/ssl-cert-snakeoil.key --skip-files '/var/lib/dpkg/info/*.md5sums' \
  --skip-dirs /usr/lib/python3/dist-packages \
  --skip-dirs /var/lib/apt/lists -s HIGH,CRITICAL --scanners vuln,misconfig,secret \
  --format json --output /tmp/trivy-report.json /
df -h /

# Full table (every finding stays visible in the build log)
sudo /tmp/trivy/trivy convert --format table /tmp/trivy-report.json

# Summary. Trivy lists a CVE once per affected package (each kernel CVE shows up
# for linux-modules, linux-headers, linux-tools, ...), so count unique CVEs too.
set +x
sudo python3 - /tmp/trivy-report.json <<'EOF'
import collections
import json
import sys

with open(sys.argv[1]) as f:
    results = json.load(f).get("Results") or []

vulns = [v for r in results for v in (r.get("Vulnerabilities") or [])]
unique = {}
for v in vulns:
    unique.setdefault(v["VulnerabilityID"], v)
fixable = {v["VulnerabilityID"] for v in vulns if v.get("FixedVersion")}
severity = collections.Counter(v.get("Severity", "UNKNOWN") for v in unique.values())

packages = collections.defaultdict(set)
for v in vulns:
    packages[v["PkgName"]].add(v["VulnerabilityID"])
top = sorted(packages.items(), key=lambda p: (-len(p[1]), p[0]))[:5]

misconfigs = sum(
    1 for r in results for m in (r.get("Misconfigurations") or []) if m.get("Status") == "FAIL"
)
secrets = sum(len(r.get("Secrets") or []) for r in results)

sev = ", ".join(f"{severity[s]} {s}" for s in ("CRITICAL", "HIGH") if severity[s]) or "none"
print("==> Trivy summary")
print(f"    CVEs:      {len(unique)} unique ({sev}) across {len(vulns)} findings")
print(f"    Fixable:   {len(fixable)} have a fixed version, {len(unique) - len(fixable)} unfixed")
if top:
    print("    Top pkgs:  " + ", ".join(f"{name} ({len(ids)})" for name, ids in top))
print(f"    Misconfig: {misconfigs} failed, Secrets: {secrets}")

# Every language target Trivy scanned, clean ones too (the table hides targets with no findings)
lang = [r for r in results if r.get("Class") == "lang-pkgs"]
print(f"    Scanned:   {len(lang)} language targets")
for r in lang:
    print(f"      {r.get('Target')} ({r.get('Type')}): {len(r.get('Vulnerabilities') or [])} HIGH/CRITICAL")
EOF
set -x

# Cleanup
sudo rm -f /tmp/trivy-report.json
sudo /tmp/trivy/trivy clean --all