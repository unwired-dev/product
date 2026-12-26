#!/usr/bin/env bash
# Fails unless every workflow grants only `contents: read` at the top level,
# grants job-level permissions only as the allowlist below names, pins every
# external action to a 40-character commit SHA, and sets
# `persist-credentials: false` on every actions/checkout step. The last two
# rules also cover the local actions in ../actions/<name>/.
# Usage: scripts/check-workflow-permissions.sh [workflow-dir]

set -euo pipefail
shopt -s nullglob

workflow_dir=${1:-"$(dirname -- "${BASH_SOURCE[0]}")/../.github/workflows"}
workflows=("$workflow_dir"/*.yml "$workflow_dir"/*.yaml)
if ((${#workflows[@]} == 0)); then
  echo "$workflow_dir: no workflow files" >&2
  exit 1
fi
actions=("$workflow_dir"/../actions/*/action.yml "$workflow_dir"/../actions/*/action.yaml)

awk '
  BEGIN {
    # Job-level grants, keyed by "<workflow file> <job id>".
    allowed["ci.yml fallow"] = "contents: read, security-events: write"
    allowed["stale-claims.yml sweep"] = "contents: read, issues: write, pull-requests: read"
  }
  function fail(file, message) {
    printf "%s: %s\n", file, message > "/dev/stderr"
    failed = 1
  }
  function end_checkout() {
    if (checkout && !persist) fail(file, "checkout at line " checkout " must set persist-credentials: false")
    checkout = 0
  }
  function end_permissions(  key) {
    in_permissions = 0
    if (permissions_job == "") { top_permissions = permissions; return }
    key = name " " permissions_job
    if (!(key in allowed) || allowed[key] != permissions)
      fail(file, "job " permissions_job " permissions \"" permissions "\" are not in the allowlist")
  }
  function end_file() {
    end_checkout()
    if (in_permissions) end_permissions()
    # A local action has no permissions of its own.
    if (file !~ /\/\.\.\/actions\// && top_permissions != "contents: read") fail(file, "top-level permissions must be exactly contents: read")
  }
  function value_after(key,  value) {
    value = $0
    sub("^[ -]*" key ":[ \t]*", "", value)
    sub(/[ \t]+#.*$/, "", value)
    gsub(/["\047]/, "", value)
    return value
  }
  FNR == 1 {
    if (file != "") end_file()
    file = FILENAME; name = file; sub(/.*\//, "", name)
    in_permissions = 0; permissions = ""; top_permissions = ""
    in_jobs = 0; job = ""; job_indent = -1
  }
  /^[ \t]*(#|$)/ { next }
  {
    match($0, /^ */); indent = RLENGTH
  }
  checkout && indent <= step_indent { end_checkout() }
  in_permissions && indent <= permissions_indent { end_permissions() }
  in_permissions {
    entry = $0; sub(/^ +/, "", entry); sub(/[ \t]+#.*$/, "", entry)
    permissions = permissions (permissions == "" ? "" : ", ") entry
    next
  }
  indent == 0 { in_jobs = ($0 ~ /^jobs:/) }
  in_jobs && indent > 0 && job_indent < 0 { job_indent = indent }
  in_jobs && indent == job_indent { job = $0; sub(/^ +/, "", job); sub(/:.*/, "", job) }
  /^ *permissions:/ && (indent == 0 || in_jobs) {
    permissions_job = indent == 0 ? "" : job
    permissions_indent = indent
    permissions = value_after("permissions")
    in_permissions = 1
    if (permissions != "") end_permissions()
    next
  }
  /^[ -]*uses:/ {
    action = value_after("uses")
    ref = action; sub(/^[^@]*@?/, "", ref)
    if (action !~ /^\.\// && (index(action, "@") == 0 || length(ref) != 40 || ref ~ /[^0-9a-f]/))
      fail(file, "line " FNR " must pin " action " to a 40-character commit SHA")
  }
  /^[ -]*uses:/ && value_after("uses") ~ /^actions\/checkout@/ {
    checkout = FNR; persist = 0
    step_indent = ($0 ~ /^ *- +uses:/) ? indent : indent - 2
  }
  checkout && /persist-credentials: false/ { persist = 1 }
  END { if (file != "") end_file(); exit failed }
' "${workflows[@]}" ${actions[@]+"${actions[@]}"}
