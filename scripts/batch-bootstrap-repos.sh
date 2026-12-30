#!/usr/bin/env bash
# Bootstrap standard CI on repos with no workflows (or refresh). Uses BROAD_REPO_TOKEN.
set -euo pipefail
export GH_TOKEN="${GH_TOKEN:-${BROAD_REPO_TOKEN:?}}"
export GITHUB_TOKEN="$GH_TOKEN"
KIT="$(cd "$(dirname "$0")/.." && pwd)"
WORKDIR="${WORKDIR:-/agent/repos/_ci-bootstrap}"
BRANCH="${BRANCH:-cursor/standard-ci-aa97}"
mkdir -p "$WORKDIR"

detect_stack() {
  local d=$1
  if [[ -f "$d/Cargo.toml" ]]; then echo rust; return; fi
  if [[ -f "$d/go.mod" ]]; then echo go; return; fi
  if [[ -f "$d/pyproject.toml" || -f "$d/setup.py" || -f "$d/requirements.txt" ]]; then echo python; return; fi
  if [[ -f "$d/package.json" ]]; then echo node; return; fi
  if [[ -f "$d/pom.xml" || -f "$d/build.gradle" || -f "$d/build.gradle.kts" ]]; then echo java; return; fi
  echo unknown
}

write_python() {
  local d=$1
  mkdir -p "$d/.github/workflows"
  cp "$KIT/examples/consumer-python-ci.yml" "$d/.github/workflows/ci.yml"
  cp "$KIT/examples/consumer-dependency-review.yml" "$d/.github/workflows/dependency-review.yml"
  # tune install/test when possible
  if [[ -f "$d/pyproject.toml" ]] && grep -q '\[project.optional-dependencies\]' "$d/pyproject.toml" 2>/dev/null; then
    if grep -q 'test' "$d/pyproject.toml" 2>/dev/null; then
      sed -i 's|pip install -e "\.\[test\]"|pip install -e ".[test]"|' "$d/.github/workflows/ci.yml"
    fi
  elif [[ -f "$d/requirements.txt" ]]; then
    sed -i 's|install-command: pip install -e "\.\[test\]"|install-command: pip install -r requirements.txt|' "$d/.github/workflows/ci.yml"
    sed -i 's|test-command: python -m unittest discover -s tests -v|test-command: python -m pytest -q||' "$d/.github/workflows/ci.yml" || true
  fi
  if [[ ! -d "$d/tests" ]]; then
    sed -i 's|test-command: python -m unittest discover -s tests -v|test-command: python -m compileall -q .|' "$d/.github/workflows/ci.yml"
  fi
}

write_node() {
  local d=$1
  mkdir -p "$d/.github/workflows"
  cat >"$d/.github/workflows/ci.yml" <<'EOF'
name: ci
on:
  pull_request:
  push:
    branches: [main, master]
concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true
jobs:
  test:
    uses: jmjava/github-actions/.github/workflows/reusable-node-ci.yml@main
    with:
      install-command: npm ci
      test-command: npm test --if-present
EOF
  cp "$KIT/examples/consumer-dependency-review.yml" "$d/.github/workflows/dependency-review.yml"
}

write_rust() {
  local d=$1
  mkdir -p "$d/.github/workflows"
  cat >"$d/.github/workflows/ci.yml" <<'EOF'
name: ci
on:
  pull_request:
  push:
    branches: [main, master]
concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true
jobs:
  test:
    uses: jmjava/github-actions/.github/workflows/reusable-rust-ci.yml@main
EOF
  cp "$KIT/examples/consumer-dependency-review.yml" "$d/.github/workflows/dependency-review.yml"
}

write_java() {
  local d=$1
  mkdir -p "$d/.github/workflows"
  cat >"$d/.github/workflows/ci.yml" <<'EOF'
name: ci
on:
  pull_request:
  push:
    branches: [main, master]
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: "21"
          cache: maven
      - name: Build
        run: |
          if [[ -f pom.xml ]]; then mvn -B -ntp test; else ./gradlew test --no-daemon; fi
EOF
  cp "$KIT/examples/consumer-dependency-review.yml" "$d/.github/workflows/dependency-review.yml"
}

write_smoke() {
  local d=$1
  mkdir -p "$d/.github/workflows"
  cat >"$d/.github/workflows/ci.yml" <<'EOF'
name: ci
on:
  pull_request:
  push:
    branches: [main, master]
jobs:
  smoke:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Repository smoke
        run: echo "CI placeholder — add stack-specific tests when this repo grows."
EOF
}

for slug in "$@"; do
  name="${slug##*/}"
  dir="$WORKDIR/$name"
  echo "=== $slug ==="
  if [[ -d "$dir/.git" ]]; then
    git -C "$dir" fetch origin --depth 1
    git -C "$dir" checkout -f main 2>/dev/null || git -C "$dir" checkout -f master
    git -C "$dir" reset --hard "origin/$(git -C "$dir" branch --show-current)"
  else
    git clone --depth 1 "https://x-access-token:${GH_TOKEN}@github.com/${slug}.git" "$dir"
  fi
  stack=$(detect_stack "$dir")
  echo "  stack=$stack"
  case "$stack" in
    python) write_python "$dir" ;;
    node) write_node "$dir" ;;
    rust) write_rust "$dir" ;;
    java) write_java "$dir" ;;
    *) write_smoke "$dir" ;;
  esac
  git -C "$dir" checkout -B "$BRANCH"
  git -C "$dir" add .github/workflows
  if git -C "$dir" diff --cached --quiet; then
    echo "  skip: workflows unchanged"
    continue
  fi
  git -C "$dir" commit -m "chore(ci): add standard GitHub Actions workflows"
  git -C "$dir" push -f "https://x-access-token:${GH_TOKEN}@github.com/${slug}.git" "$BRANCH"
  if gh pr list --repo "$slug" --head "$BRANCH" --json number -q '.[0].number' 2>/dev/null | grep -q .; then
    echo "  PR already open"
  else
    gh pr create --repo "$slug" --head "$BRANCH" --base main --title "chore(ci): standard GitHub Actions" \
      --body "Adds ci.yml (+ dependency review where applicable) via [jmjava/github-actions](https://github.com/jmjava/github-actions)." \
      2>/dev/null || gh pr create --repo "$slug" --head "$BRANCH" --base master --title "chore(ci): standard GitHub Actions" \
      --body "Adds ci.yml via jmjava/github-actions." 2>&1 || echo "  pr create failed"
  fi
done