#!/bin/bash

# Runs the CIS benchmark from ComplianceAsCode's SCAP Security Guide
# (https://github.com/ComplianceAsCode/content) against the build VM with
# OpenSCAP, driven from the machine running packer over packer's SSH connection.
#
# 1. Downloads the SSG release on the build machine (cached, sha512 checked) and
#    copies the datastream matching the VM's OS (e.g. ssg-ubuntu2404-ds.xml).
# 2. Installs openscap-scanner on the VM, runs `oscap xccdf eval`, then purges
#    exactly the packages it installed. Nothing is left in the image.
# 3. Copies the reports back to logs/cis-<image>.{html,arf.xml,log,failed.txt}
#    and prints a one line summary.
#
# Never fails the build: this is for tracking, not gating.
#
# Env (set by the packer shell-local provisioner):
#   CIS_HOST, CIS_USER, CIS_SSH_KEY, CIS_IMAGE
# Optional:
#   CIS_SSG_VERSION  SSG release, e.g. 0.1.83 (default: latest release)
#   CIS_PROFILE      SSG profile (default: cis_level1_server)

set -euo pipefail

CIS_PROFILE="${CIS_PROFILE:-cis_level1_server}"
ssg_repo="https://github.com/ComplianceAsCode/content"

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
logs_dir=$(mkdir -p "${script_dir}/../logs" && cd "${script_dir}/../logs" && pwd)
cache_dir="${XDG_CACHE_HOME:-${HOME}/.cache}/proxmox-images/ssg"
name="cis-${CIS_IMAGE}"
report="${logs_dir}/${name}"

work_dir=$(mktemp -d)
trap 'rm -rf "${work_dir}"' EXIT
key_file="${work_dir}/key"
(umask 077 && printf '%s\n' "${CIS_SSH_KEY}" >"${key_file}")

ssh_opts=(-i "${key_file}" -o BatchMode=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
target="${CIS_USER}@${CIS_HOST}"

skip() {
  echo "CIS scan skipped: $*"
  exit 0
}

command -v unzip >/dev/null || skip "unzip is not installed on the build machine"

# Resolve and download the SSG release
version="${CIS_SSG_VERSION:-}"
if [[ -z "${version}" ]]; then
  latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "${ssg_repo}/releases/latest") ||
    skip "could not look up the latest SSG release"
  version="${latest##*/v}"
fi
zip_name="scap-security-guide-${version}.zip"
zip_file="${cache_dir}/${zip_name}"

if [[ ! -s "${zip_file}" ]]; then
  mkdir -p "${cache_dir}"
  echo "Downloading SSG ${version}"
  {
    curl -fsSL -o "${work_dir}/${zip_name}" "${ssg_repo}/releases/download/v${version}/${zip_name}" &&
      curl -fsSL -o "${work_dir}/${zip_name}.sha512" "${ssg_repo}/releases/download/v${version}/${zip_name}.sha512"
  } || skip "could not download SSG ${version}"
  (cd "${work_dir}" && sha512sum --quiet -c "${zip_name}.sha512") ||
    skip "SSG ${version} checksum mismatch"
  # mv so parallel builds never see a partial file
  mv "${work_dir}/${zip_name}" "${zip_file}"
fi

# Pick the datastream for the VM's OS, e.g. ubuntu + 24.04 -> ubuntu2404
read -r product remote_dir < <(ssh "${ssh_opts[@]}" "${target}" \
  '. /etc/os-release && echo "${ID}${VERSION_ID//./}" "$(mktemp -d)"') || true
[[ -n "${remote_dir:-}" ]] || skip "could not connect to ${target}"
ds_name="ssg-${product}-ds.xml"
{
  unzip -p "${zip_file}" "scap-security-guide-${version}/${ds_name}" >"${work_dir}/ds.xml" 2>/dev/null &&
    [[ -s "${work_dir}/ds.xml" ]]
} || skip "SSG ${version} has no ${ds_name}"
scp -q "${ssh_opts[@]}" "${work_dir}/ds.xml" "${target}:${remote_dir}/ds.xml" ||
  skip "could not copy ${ds_name} to ${target}"

echo "Running CIS benchmark (SSG ${version}, ${CIS_PROFILE}) against ${target}, report: logs/${name}.html"

# oscap exit codes: 0 all passed, 2 some rules failed, anything else is an error
# running the scan itself.
rc=0
ssh "${ssh_opts[@]}" "${target}" sudo bash -s -- "${remote_dir}" \
  "xccdf_org.ssgproject.content_profile_${CIS_PROFILE}" <<'EOF' || rc=$?
set -euo pipefail
dir=$1
profile=$2
export DEBIAN_FRONTEND=noninteractive

installed() {
  dpkg-query -W -f '${db:Status-Abbrev} ${Package}\n' | awk '$1 == "ii" { print $2 }' | sort -u
}

before=$(installed)
cleanup() {
  # Purge only what we installed, so the image is left as it was.
  new=$(comm -13 <(echo "${before}") <(installed))
  if [[ -n "${new}" ]]; then
    # shellcheck disable=SC2086
    apt-get purge -y -qq ${new} >>"${dir}/apt.log" 2>&1 || echo "failed to purge: ${new}" >&2
  fi
  chown -R "${SUDO_USER}:" "${dir}"
}
trap cleanup EXIT

if ! apt-get install -y -qq --no-install-recommends openscap-scanner >"${dir}/apt.log" 2>&1; then
  apt-get update -qq >>"${dir}/apt.log" 2>&1
  apt-get install -y -qq --no-install-recommends openscap-scanner >>"${dir}/apt.log" 2>&1
fi

oscap xccdf eval --profile "${profile}" --results-arf "${dir}/arf.xml" \
  --report "${dir}/report.html" "${dir}/ds.xml" >"${dir}/oscap.log" 2>&1
EOF

fetch() {
  scp -q "${ssh_opts[@]}" "${target}:${remote_dir}/$1" "$2" 2>/dev/null || true
}
fetch report.html "${report}.html"
fetch arf.xml "${report}.arf.xml"
fetch oscap.log "${report}.log"
fetch apt.log "${work_dir}/apt.log"
ssh "${ssh_opts[@]}" "${target}" "rm -rf '${remote_dir}'" || true

if [[ ${rc} -ne 0 && ${rc} -ne 2 ]] || [[ ! -s "${report}.log" ]]; then
  echo "CIS scan failed to run (exit ${rc}), see logs/${name}.log"
  if [[ -s "${work_dir}/apt.log" ]]; then
    tail -n 20 "${work_dir}/apt.log"
  fi
  exit 0
fi

# oscap prints Title/Rule/Ident/Result lines for each rule
awk -F'\t' '/^Title/ { title = $2 } /^Result/ && $2 == "fail" { print title }' \
  "${report}.log" >"${report}.failed.txt"
awk -F'\t' -v version="${version}" -v profile="${CIS_PROFILE}" -v name="${name}" '
  /^Result/ { count[$2]++ }
  END {
    other = 0
    for (r in count) if (r != "pass" && r != "fail" && r != "notapplicable") other += count[r]
    printf "CIS summary (SSG %s, %s): %d passed, %d failed, %d not applicable, %d other (failed rules: logs/%s.failed.txt)\n",
      version, profile, count["pass"], count["fail"], count["notapplicable"], other, name
  }' "${report}.log"
