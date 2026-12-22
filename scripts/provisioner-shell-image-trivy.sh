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

# Free the downloaded .debs before Trivy's ~1 GB DB lands on the 10G root disk (the
# elasticsearch image's ES + Kibana debs alone are ~1 GB). The cleanup script cleans again.
sudo apt clean
df -h /

# Download and install
mkdir -p /tmp/trivy
curl -L -o /tmp/trivy.tar.gz https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz
tar -xzvf /tmp/trivy.tar.gz -C /tmp/trivy

# Run, saving JSON so the table and the summary come from the same scan
sudo /tmp/trivy/trivy fs --timeout 15m --skip-files '/etc/ssh/ssh_host_*_key' --skip-dirs /dev --skip-dirs /proc \
  --skip-dirs /sys --skip-dirs /run --skip-dirs /var/run --skip-dirs /tmp --skip-dirs /var/cache/apt \
  --skip-files /etc/ssl/private/ssl-cert-snakeoil.key \
  --skip-dirs /var/lib/apt/lists -s HIGH,CRITICAL --scanners vuln,misconfig,secret \
  --format json --output /tmp/trivy-report.json /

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
EOF
set -x

# Cleanup
sudo rm -f /tmp/trivy-report.json
sudo /tmp/trivy/trivy clean --all