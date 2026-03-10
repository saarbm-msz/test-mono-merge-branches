#!/usr/bin/env bash
# =============================================================================
# MONOREPO MIGRATION SCRIPT
# Merges multiple GitHub repos into one monorepo, preserving full git history.
#
# main     = clean scaffold only (package.json, .gitignore, turbo.json)
# repo/br  = every branch from every source repo, namespaced
# mono/br  = combined branches defined in branch-map.json
#
# Run with: bash migrate-to-mono.sh
# =============================================================================

set -euo pipefail

# Guard: only flipped to true right before the push block.
# If anything exits early (set -e) or fails silently, push never runs.
READY_TO_PUSH=false

# --- CONFIG ------------------------------------------------------------------
MONO_REPO_PATH="/c/Users/Saar/Desktop/MilestoneZero/mono-test"
MONO_REPO_NAME="test-mono"   # used in root package.json "name" field

# Set to the GitHub URL of the new monorepo to push to at the end.
# Leave empty ("") to skip the push step.
PUSH_TARGET="https://github.com/saarbm-msz/test-mono-merge-branches.git"

# Set to true to do a full local run without pushing anything.
# Use this to verify branch structure before committing to a push.
SKIP_PUSH=false

# Format: "name|url|branch"  (branch = the default/main branch of that repo)
REPOS=(
    "carddemo|https://github.com/aws-samples/aws-mainframe-modernization-carddemo.git|main"
    "zopeneditor|https://github.com/IBM/zopeneditor-sample.git|main"
)
# --- END CONFIG --------------------------------------------------------------

TEMP_DIR="$MONO_REPO_PATH/_migration_tmp"
# Relative path — Python resolves this from cwd, avoiding Git Bash vs Windows path issues
BRANCH_MAP_FILE="branch-map.json"

# ─── Colors ──────────────────────────────────────────────────────────────────

CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
GRAY='\033[0;90m'
WHITE='\033[1;37m'
RESET='\033[0m'

step()  { echo -e "\n${CYAN}==> $1${RESET}"; }
ok()    { echo -e "    ${GREEN}[OK]${RESET} $1"; }
warn()  { echo -e "    ${YELLOW}[WARN]${RESET} $1"; }
error() { echo -e "${RED}[ERROR]${RESET} $1"; }

# ─── Preflight checks ────────────────────────────────────────────────────────

step "Checking prerequisites..."

if ! command -v git &>/dev/null; then
    error "git is not installed or not in PATH."
    exit 1
fi
ok "git found ($(git --version))"

if ! git filter-repo --version &>/dev/null 2>&1; then
    if ! python -m git_filter_repo --version &>/dev/null 2>&1; then
        echo -e "${RED}
[ERROR] git-filter-repo is not installed.

Install it with:
    pip install git-filter-repo

Then re-run this script.
${RESET}"
        exit 1
    fi
fi
ok "git-filter-repo found"

if [ ! -f "$BRANCH_MAP_FILE" ]; then
    warn "branch-map.json not found - no combined mono/* branches will be created."
fi

if ! command -v node &>/dev/null; then
    warn "node not found in PATH - you will need it to use workspaces after migration."
fi

ok "Preflight complete"

# ─── Validate config ─────────────────────────────────────────────────────────

step "Validating config..."

for entry in "${REPOS[@]}"; do
    name="${entry%%|*}"
    url="${entry#*|}"
    url="${url%|*}"
    if [[ "$url" == *"your-org"* ]]; then
        error "Repo '$name' still has a placeholder URL: $url"
        error "Please edit the CONFIG block at the top of this script."
        exit 1
    fi
done

ok "Config looks good"

# ─── Init monorepo ───────────────────────────────────────────────────────────

step "Initialising monorepo at $MONO_REPO_PATH ..."

mkdir -p "$MONO_REPO_PATH"

if [ ! -d "$MONO_REPO_PATH/.git" ]; then
    git -C "$MONO_REPO_PATH" init -b main 2>/dev/null || git -C "$MONO_REPO_PATH" init
    ok "git init done"
else
    ok "git repo already exists, skipping init"
fi

# ─── Root package.json ───────────────────────────────────────────────────────

PKG_JSON="$MONO_REPO_PATH/package.json"
if [ ! -f "$PKG_JSON" ]; then
    step "Creating root package.json..."
    cat > "$PKG_JSON" <<EOF
{
  "name": "$MONO_REPO_NAME",
  "version": "0.0.0",
  "private": true,
  "workspaces": ["apps/*"],
  "scripts": {
    "build": "npm run build --workspaces --if-present",
    "test":  "npm run test --workspaces --if-present",
    "lint":  "npm run lint --workspaces --if-present",
    "dev":   "npm run dev --workspaces --if-present"
  }
}
EOF
    ok "package.json created"
fi

# ─── .gitignore ──────────────────────────────────────────────────────────────

GITIGNORE="$MONO_REPO_PATH/.gitignore"
if [ ! -f "$GITIGNORE" ]; then
    step "Creating .gitignore..."
    cat > "$GITIGNORE" <<'EOF'
node_modules/
dist/
build/
.env
.env.local
.env.*.local
*.log
.DS_Store
.turbo/
_migration_tmp/
EOF
    ok ".gitignore created"
fi

# ─── turbo.json scaffold ─────────────────────────────────────────────────────

TURBO_JSON="$MONO_REPO_PATH/turbo.json"
if [ ! -f "$TURBO_JSON" ]; then
    step "Creating turbo.json scaffold..."
    cat > "$TURBO_JSON" <<'EOF'
{
  "$schema": "https://turbo.build/schema.json",
  "pipeline": {
    "build": {
      "dependsOn": ["^build"],
      "outputs": ["dist/**"]
    },
    "test": {
      "dependsOn": ["^build"]
    },
    "lint": {},
    "dev": {
      "cache": false,
      "persistent": true
    }
  }
}
EOF
    ok "turbo.json created"
fi

# ─── apps/ directory ─────────────────────────────────────────────────────────

mkdir -p "$MONO_REPO_PATH/apps"

# ─── Initial commit — this is the ONLY commit that ever lands on main ────────

if ! git -C "$MONO_REPO_PATH" log --oneline -1 &>/dev/null; then
    step "Creating initial monorepo commit (this is all that main will ever have)..."
    git -C "$MONO_REPO_PATH" add .
    git -C "$MONO_REPO_PATH" commit -m "chore: initialise monorepo structure"
    ok "Initial commit done — main is now permanently clean"
fi

# Capture the scaffold commit SHA — all mono/* branches start from here
scaffold_commit=$(git -C "$MONO_REPO_PATH" log --oneline --reverse | head -1 | awk '{print $1}')

# ─── Migrate each repo ───────────────────────────────────────────────────────
# No code is ever merged into main.
# All branches land as <repo>/<branch> namespaced local branches only.

mkdir -p "$TEMP_DIR"

for entry in "${REPOS[@]}"; do
    IFS='|' read -r name url branch <<< "$entry"
    tmp_repo="$TEMP_DIR/$name-tmp"

    step "[$name] Starting migration from $url ..."

    # 1. Clone (all branches)
    if [ -d "$tmp_repo" ]; then
        warn "[$name] Temp clone already exists - removing and re-cloning..."
        rm -rf "$tmp_repo"
    fi

    echo -e "    ${GRAY}Cloning $url ...${RESET}"
    if ! git clone --no-local "$url" "$tmp_repo"; then
        error "[$name] git clone failed. Check the URL and your network/auth."
        exit 1
    fi
    ok "[$name] Cloned"

    # 2. Materialise all remote branches as local before stripping origin
    echo -e "    ${GRAY}Materialising all remote branches as local branches...${RESET}"
    git -C "$tmp_repo" branch -r \
        | grep -v HEAD \
        | grep -v "origin/$branch$" \
        | sed 's|origin/||' \
        | while read -r remote_branch; do
            git -C "$tmp_repo" branch "$remote_branch" "origin/$remote_branch"
          done || true   # ok if grep finds no non-default branches

    all_branches=( $(git -C "$tmp_repo" branch | sed 's/[* ]//g') )
    ok "[$name] Branches found: ${all_branches[*]}"

    # 3. Remove origin — can't accidentally push back to the original repo
    git -C "$tmp_repo" remote remove origin
    ok "[$name] Origin remote removed (original repo is safe)"

    # 4. Rewrite ALL branch histories: prefix every file path with apps/<name>/
    echo -e "    ${GRAY}Rewriting history (all branches -> apps/$name/)...${RESET}"
    if ! git -C "$tmp_repo" filter-repo --to-subdirectory-filter "apps/$name" --force; then
        error "[$name] git filter-repo failed."
        exit 1
    fi
    ok "[$name] History rewritten across all branches"

    # 5. Add temp clone as a remote to the monorepo and fetch everything
    remote_name="migration-$name"
    git -C "$MONO_REPO_PATH" remote remove "$remote_name" 2>/dev/null || true
    git -C "$MONO_REPO_PATH" remote add "$remote_name" "$tmp_repo"
    git -C "$MONO_REPO_PATH" fetch "$remote_name" --no-tags
    ok "[$name] All branches fetched into monorepo"

    # 6. Create namespaced local branches for every branch (including default)
    #    e.g. main    from carddemo -> carddemo/main
    #         feature from carddemo -> carddemo/feature
    echo -e "    ${GRAY}Creating namespaced branches ($name/<branch>)...${RESET}"
    for lb in "${all_branches[@]}"; do
        namespaced="$name/$lb"
        git -C "$MONO_REPO_PATH" branch "$namespaced" "$remote_name/$lb" 2>/dev/null \
            && echo -e "    ${GRAY}  created: $namespaced${RESET}" \
            || warn "[$name] Could not create $namespaced (may already exist)"
    done
    ok "[$name] All branches available as $name/<branch>"

    # 7. Clean up the temporary remote reference
    git -C "$MONO_REPO_PATH" remote remove "$remote_name"

    ok "[$name] Done"
done

# ─── Cleanup temp folder ─────────────────────────────────────────────────────

step "Cleaning up temp clones..."
rm -rf "$TEMP_DIR"
ok "Temp folder removed"

# ─── Combined branches from branch-map.json ──────────────────────────────────
# Each entry in branch-map.json becomes a real branch, named exactly as the key.
# Convention: prefix keys with "mono/" to distinguish them (e.g. "mono/dev").
# Each combined branch starts from the scaffold commit so there are no conflicts
# between repos — every app's files come from exactly one source.

if [ -f "$BRANCH_MAP_FILE" ]; then
    step "Creating combined branches from branch-map.json ..."

    # Parse with Python (already installed for git-filter-repo)
    # Output: one line per mapping — "target|repo|source_branch"
    # Capture output + exit code explicitly — mapfile alone swallows Python errors
    if ! python_out=$(python -c "
import json
with open('$BRANCH_MAP_FILE') as f:
    data = json.load(f)
for target, repos in data.items():
    for repo, branch in repos.items():
        print(f'{target}|{repo}|{branch}')
"); then
        error "Failed to parse branch-map.json — check the file is valid JSON and the path is correct."
        exit 1
    fi
    # Strip \r — Python on Windows outputs \r\n; the \r corrupts variable values
    python_out=$(echo "$python_out" | tr -d '\r')
    mapfile -t branch_map_entries <<< "$python_out"

    # Collect unique target branch names (preserving order)
    declare -a target_order=()
    declare -A seen_targets=()
    for entry in "${branch_map_entries[@]}"; do
        target="${entry%%|*}"
        if [ -z "${seen_targets[$target]+_}" ]; then
            seen_targets["$target"]=1
            target_order+=("$target")
        fi
    done

    for target in "${target_order[@]}"; do
        step "  Building combined branch: $target"

        # Start from the clean scaffold commit — not from main
        # This means no conflicts: each app comes from one source only
        git -C "$MONO_REPO_PATH" checkout -b "$target" "$scaffold_commit" 2>/dev/null \
            || git -C "$MONO_REPO_PATH" checkout "$target"

        for entry in "${branch_map_entries[@]}"; do
            entry_target="${entry%%|*}"
            rest="${entry#*|}"
            repo="${rest%%|*}"
            source_branch="${rest#*|}"

            [ "$entry_target" != "$target" ] && continue

            namespaced="$repo/$source_branch"

            if git -C "$MONO_REPO_PATH" branch --list "$namespaced" | grep -q .; then
                echo -e "    ${GRAY}Merging $namespaced into $target ...${RESET}"
                if ! git -C "$MONO_REPO_PATH" merge "$namespaced" \
                        --no-edit \
                        --allow-unrelated-histories \
                        -m "chore: merge $namespaced into $target"; then
                    echo -e "${RED}
[ERROR] Conflict merging $namespaced into $target.

To resolve:
  1. cd $MONO_REPO_PATH
  2. git status
  3. Resolve conflicts manually
  4. git add . && git commit
${RESET}"
                    exit 1
                fi
                ok "    $namespaced → $target"
            else
                warn "  '$namespaced' not found — skipping $repo for '$target'"
            fi
        done

        ok "Branch '$target' ready"
    done

    # Return to main
    git -C "$MONO_REPO_PATH" checkout main
    ok "All combined branches created"
else
    warn "branch-map.json not found — no combined branches created"
fi

# ─── Push everything to target remote ────────────────────────────────────────
# All work above completed successfully — safe to push now.
READY_TO_PUSH=true

if [ "$SKIP_PUSH" = true ]; then
    echo -e "\n${YELLOW}  [SKIP_PUSH=true] Skipping push. Verify locally with:${RESET}"
    echo -e "    ${GRAY}git -C \"$MONO_REPO_PATH\" branch -a${RESET}"
    echo -e "    ${GRAY}git -C \"$MONO_REPO_PATH\" log --oneline mono/main${RESET}"
    echo -e "    ${GRAY}git -C \"$MONO_REPO_PATH\" log --oneline --graph mono/dev${RESET}"
    echo -e "    ${GRAY}git -C \"$MONO_REPO_PATH\" log --oneline carddemo/main${RESET}"
    echo ""
fi

if [ "$READY_TO_PUSH" = true ] && [ "$SKIP_PUSH" = false ] && [ -n "$PUSH_TARGET" ]; then
    step "Pushing all branches to $PUSH_TARGET ..."

    git -C "$MONO_REPO_PATH" remote remove origin 2>/dev/null || true
    git -C "$MONO_REPO_PATH" remote add origin "$PUSH_TARGET"

    if ! git -C "$MONO_REPO_PATH" push --all -u origin; then
        echo -e "${RED}
[ERROR] Push to $PUSH_TARGET failed.

Common causes:
  - Not authenticated: run 'gh auth login' or configure a personal access token
  - The remote already has commits (must be empty for first push)

Push manually:
  cd $MONO_REPO_PATH
  git push --all -u origin
${RESET}"
        exit 1
    fi
    ok "Pushed all branches to $PUSH_TARGET"
fi

# ─── Summary ─────────────────────────────────────────────────────────────────

echo -e "\n${GREEN}============================================================${RESET}"
echo -e "${GREEN}  Migration complete!${RESET}"
echo -e "${GREEN}============================================================${RESET}"
echo ""
echo -e "${WHITE}  Monorepo:${RESET} $MONO_REPO_PATH"
[ -n "$PUSH_TARGET" ] && echo -e "${WHITE}  Pushed to:${RESET} $PUSH_TARGET"
echo ""
echo -e "${WHITE}  Branch structure:${RESET}"
echo -e "    ${GRAY}main              — clean scaffold only (package.json, .gitignore, turbo.json)${RESET}"
for entry in "${REPOS[@]}"; do
    IFS='|' read -r name url def_branch <<< "$entry"
    echo -e "    ${GRAY}$name/<branch>    — every branch from the $name repo${RESET}"
done
if [ -f "$BRANCH_MAP_FILE" ]; then
    python -c "
import json
with open('$BRANCH_MAP_FILE') as f:
    data = json.load(f)
for target, repos in data.items():
    parts = ', '.join(f'{r}:{b}' for r, b in repos.items())
    print(f'    \033[0;90m{target:<18}— combined: {parts}\033[0m')
" 2>/dev/null || warn "Could not print branch-map summary"
fi
echo ""
echo -e "${WHITE}  Useful commands:${RESET}"
echo -e "    ${GRAY}git branch -a                              # see all branches${RESET}"
echo -e "    ${GRAY}git log --oneline mono/main                # combined main history${RESET}"
echo -e "    ${GRAY}git log --oneline --graph mono/dev         # dev history graph${RESET}"
echo ""
echo -e "${WHITE}  For your real repos — edit the CONFIG block and branch-map.json, then:${RESET}"
echo -e "    ${GRAY}rm -rf .git apps package.json .gitignore turbo.json _migration_tmp${RESET}"
echo -e "    ${GRAY}bash migrate-to-mono.sh${RESET}"
echo ""
