#!/usr/bin/env bash
set -euo pipefail

workspace=web/pnpm-workspace.yaml
lockfile=web/pnpm-lock.yaml
dockerfile=build/package/Dockerfile.server

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

assert_contains() {
  local file=$1
  local text=$2
  grep -Fq -- "$text" "$file" || fail "$file is missing: $text"
}

assert_absent() {
  local file=$1
  local text=$2
  if grep -Fq -- "$text" "$file"; then
    fail "$file contains disallowed package entry: $text"
  fi
}

assert_contains "$workspace" "autoInstallPeers: false"
for adapter in cssom html-escaper uhyphen; do
  assert_contains "$workspace" "$adapter: \"link:./vendor/$adapter\""
  assert_contains "$lockfile" "$adapter: link:./vendor/$adapter"
  assert_contains "$lockfile" "$adapter: link:vendor/$adapter"
done

for package in \
  "cssom@" \
  "html-escaper@" \
  "uhyphen@" \
  "css.escape@" \
  "min-indent@" \
  "@testing-library/jest-dom@" \
  "data-urls@" \
  "rrweb-cssom@" \
  "jsdom@" \
  "happy-dom@"; do
  assert_absent "$lockfile" "$package"
done

# The Node image is digest-pinned and updated by Renovate, so the policy checks the
# shape of the pin (Node 22 Alpine, full sha256 digest) instead of one fixed digest.
grep -Eq '^# node:22\.[0-9]+\.[0-9]+-alpine$' "$dockerfile" || fail "$dockerfile must document the Node 22 Alpine image tag"
grep -Eq '^ARG NODE_IMAGE=node@sha256:[0-9a-f]{64}$' "$dockerfile" || fail "$dockerfile must pin NODE_IMAGE by sha256 digest"
node_base="FROM \${NODE_IMAGE} AS frontend-builder"
# pnpm in the image must match the version web/package.json declares.
pnpm_version=$(sed -nE 's/.*"packageManager": "pnpm@([0-9.]+)".*/\1/p' web/package.json)
[[ -n "$pnpm_version" ]] || fail "web/package.json must declare packageManager pnpm@<version>"
corepack_enable="RUN corepack enable && corepack prepare pnpm@${pnpm_version} --activate"
pnpm_activate="corepack prepare pnpm@${pnpm_version} --activate"
assert_contains "$dockerfile" "$node_base"
assert_contains "$dockerfile" "$corepack_enable"
assert_absent "$dockerfile" "npm install --global"
assert_contains "$dockerfile" "$pnpm_activate"

workspace_copy='COPY web/package.json web/pnpm-lock.yaml web/pnpm-workspace.yaml ./'
vendor_copy='COPY web/vendor ./vendor'
patch_copy='COPY web/patches ./patches'
install_command='RUN pnpm install --frozen-lockfile --ignore-scripts'
assert_contains "$dockerfile" "$workspace_copy"
assert_contains "$dockerfile" "$vendor_copy"
assert_contains "$dockerfile" "$patch_copy"
assert_contains "$dockerfile" "$install_command"

workspace_line=$(grep -Fn -- "$workspace_copy" "$dockerfile" | cut -d: -f1)
vendor_line=$(grep -Fn -- "$vendor_copy" "$dockerfile" | cut -d: -f1)
patch_line=$(grep -Fn -- "$patch_copy" "$dockerfile" | cut -d: -f1)
install_line=$(grep -Fn -- "$install_command" "$dockerfile" | cut -d: -f1)
if (( workspace_line >= install_line || vendor_line >= install_line || patch_line >= install_line )); then
  fail "Dockerfile must copy workspace policy, local vendor packages, and pnpm patches before pnpm install"
fi

node --input-type=module <<'NODE'
import { parse } from './web/vendor/cssom/index.js';
import { escape, unescape } from './web/vendor/html-escaper/index.js';
import uhyphen from './web/vendor/uhyphen/index.js';

const sheet = parse('.card { display: grid; }');
const index = sheet.insertRule('.badge { display: inline-flex; }');
if (index !== 0 || sheet.cssRules.length !== 1) {
  throw new Error('local CSSOM adapter insertRule contract failed');
}
sheet.deleteRule(0);
if (sheet.cssRules.length !== 0) {
  throw new Error('local CSSOM adapter deleteRule contract failed');
}
if (uhyphen('backgroundColor') !== 'background-color') {
  throw new Error('local uhyphen adapter contract failed');
}
const escaped = escape('<button aria-label="x&y">');
if (escaped !== '&lt;button aria-label=&quot;x&amp;y&quot;&gt;' || unescape(escaped) !== '<button aria-label="x&y">') {
  throw new Error('local html-escaper adapter contract failed');
}
NODE

echo "Frontend dependency policy verified."
