#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ECOSYSTEM_ROOT="$(cd "$SOURCE_ROOT/.." && pwd)"
KNOWLEDGE_ROOT="$ECOSYSTEM_ROOT/knowledge"
LOCAL_ROOT="$ECOSYSTEM_ROOT/local"

FAILURES=0

echo "=== Personal Agent Harness — Deterministic Local Verification ==="
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Source root: $SOURCE_ROOT"

echo ""
echo "[1/5] Checking repository separation and remotes (ADR-011/012)..."
if [ -d "$SOURCE_ROOT/.git" ] || [ -f "$SOURCE_ROOT/.git" ]; then
  SOURCE_REMOTES="$(git -C "$SOURCE_ROOT" remote -v)"
  if [ -n "$SOURCE_REMOTES" ]; then
    echo "FAIL: Unexpected Git remote configured in source/:"
    echo "$SOURCE_REMOTES"
    FAILURES=$((FAILURES + 1))
  else
    echo "PASS: source/ is a local Git repo with zero remotes."
  fi
else
  echo "FAIL: source/ is not a Git repository."
  FAILURES=$((FAILURES + 1))
fi

if [ -d "$KNOWLEDGE_ROOT/.git" ]; then
  KNOWLEDGE_REMOTES="$(git -C "$KNOWLEDGE_ROOT" remote -v)"
  if [ -n "$KNOWLEDGE_REMOTES" ]; then
    echo "FAIL: Unexpected Git remote configured in knowledge/:"
    echo "$KNOWLEDGE_REMOTES"
    FAILURES=$((FAILURES + 1))
  else
    echo "PASS: knowledge/ is a separate local Git repo with zero remotes."
  fi
else
  echo "INFO: knowledge/ not present adjacent to this worktree (or not initialized)."
fi

echo ""
echo "[2/5] Checking for private knowledge/ or local/ leakage inside source/..."
if [ -e "$SOURCE_ROOT/knowledge" ] || [ -e "$SOURCE_ROOT/local" ]; then
  echo "FAIL: knowledge/ or local/ directory found inside source/!"
  FAILURES=$((FAILURES + 1))
else
  echo "PASS: No knowledge/ or local/ paths inside source/."
fi

echo ""
echo "[3/5] Running secret pattern scan on tracked files in source/..."
SECRET_HITS=0
while IFS= read -r relpath; do
  [ -z "$relpath" ] && continue
  if [ "$relpath" = "scripts/verify.sh" ]; then
    continue
  fi
  if grep -nE '(sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|Bearer [A-Za-z0-9._-]{20,})' "$SOURCE_ROOT/$relpath" >/dev/null 2>&1; then
    echo "FAIL: Potential secret pattern found in $relpath"
    SECRET_HITS=$((SECRET_HITS + 1))
  fi
done < <(git -C "$SOURCE_ROOT" ls-files)

if [ "$SECRET_HITS" -gt 0 ]; then
  FAILURES=$((FAILURES + 1))
else
  echo "PASS: Zero secret patterns found in tracked source/ files."
fi

echo ""
echo "[4/5] Checking Apple SwiftPM package (clients/apple)..."
if [ -f "$SOURCE_ROOT/clients/apple/Package.swift" ]; then
  if command -v swift >/dev/null 2>&1; then
    SWIFTPM_CACHE="${SWIFTPM_CACHE:-$LOCAL_ROOT/swiftpm-cache}"
    SWIFTPM_SCRATCH="${SWIFTPM_SCRATCH:-$LOCAL_ROOT/swiftpm-scratch/verify}"
    CLANG_CACHE="${CLANG_MODULE_CACHE_PATH:-$LOCAL_ROOT/clang-module-cache}"
    mkdir -p "$SWIFTPM_CACHE" "$SWIFTPM_SCRATCH" "$CLANG_CACHE"
    SWIFT_ENV_PREFIX=""
    if swift --version </dev/null >/dev/null 2>&1; then
      SWIFT_VER="$(swift --version </dev/null | head -n 1)"
      echo "Running: swift build & swift test ($SWIFT_VER)"
    else
      echo "STATUS: BLOCKED (Xcode license not yet accepted — open Xcode once or run 'sudo xcodebuild -license accept')"
      if [ -d "/Library/Developer/CommandLineTools" ] && DEVELOPER_DIR=/Library/Developer/CommandLineTools swift --version </dev/null >/dev/null 2>&1; then
        SWIFT_ENV_PREFIX="DEVELOPER_DIR=/Library/Developer/CommandLineTools"
        SWIFT_VER="$(DEVELOPER_DIR=/Library/Developer/CommandLineTools swift --version </dev/null | head -n 1)"
        echo "Running CLT fallback: swift build & swift test ($SWIFT_VER)"
      else
        SWIFT_ENV_PREFIX="UNAVAILABLE"
      fi
    fi
    if [ "$SWIFT_ENV_PREFIX" != "UNAVAILABLE" ]; then
      # Optional SWIFTPM_EXTRA_FLAGS (e.g. "--disable-sandbox" when running inside a nested sandbox)
      # shellcheck disable=SC2086
      if env $SWIFT_ENV_PREFIX CLANG_MODULE_CACHE_PATH="$CLANG_CACHE" swift build ${SWIFTPM_EXTRA_FLAGS:-} --package-path "$SOURCE_ROOT/clients/apple" --cache-path "$SWIFTPM_CACHE" --scratch-path "$SWIFTPM_SCRATCH" && \
         env $SWIFT_ENV_PREFIX CLANG_MODULE_CACHE_PATH="$CLANG_CACHE" swift test ${SWIFTPM_EXTRA_FLAGS:-} --package-path "$SOURCE_ROOT/clients/apple" --cache-path "$SWIFTPM_CACHE" --scratch-path "$SWIFTPM_SCRATCH"; then
        echo "PASS: Apple SwiftPM build and tests passed."
      else
        echo "FAIL: Apple SwiftPM build or tests failed."
        FAILURES=$((FAILURES + 1))
      fi
    fi
  else
    echo "STATUS: BLOCKED (swift not installed)"
  fi
else
  echo "STATUS: NOT_RUN (clients/apple/Package.swift not present yet)"
fi

echo ""
echo "[5/5] Checking Rust runtime workspace (runtime/)..."
if [ -f "$SOURCE_ROOT/runtime/Cargo.toml" ]; then
  if command -v cargo >/dev/null 2>&1 && command -v rustc >/dev/null 2>&1; then
    export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$LOCAL_ROOT/cargo-target}"
    mkdir -p "$CARGO_TARGET_DIR"
    echo "Running: cargo fmt --check, cargo check --workspace, cargo clippy, cargo test ($(rustc --version))"
    if (cd "$SOURCE_ROOT/runtime" && cargo fmt --check && cargo check --workspace && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace); then
      echo "PASS: Rust workspace fmt, check, clippy, and tests passed."
    else
      echo "FAIL: Rust workspace checks or tests failed."
      FAILURES=$((FAILURES + 1))
    fi
  else
    echo "STATUS: BLOCKED (rustc/cargo not installed on this host)"
  fi
else
  echo "STATUS: NOT_RUN (runtime/Cargo.toml not present yet)"
fi

echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "=== VERIFICATION FAILED ($FAILURES failure(s)) ==="
  exit 1
else
  echo "=== VERIFICATION COMPLETE (0 failures; see BLOCKED items above if any) ==="
  exit 0
fi
