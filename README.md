# Monorepo Migration Script

Merges multiple GitHub repos into a single monorepo while preserving full git history. After migration, commits from each repo appear as if they always lived under `apps/<name>/` - no submodules, no tricks.

## Result Structure

```
mono/
├── apps/
│   ├── back/
│   ├── front/
│   ├── llm/
│   └── agent/
├── package.json     ← npm workspaces root
├── turbo.json       ← Turborepo scaffold (opt-in)
└── .gitignore
```

## Prerequisites

### 1. Git
Already installed if you can run `git --version`.

### 2. git-filter-repo
Required to rewrite commit history. Install via pip:

```powershell
pip install git-filter-repo
```

Verify:
```powershell
git filter-repo --version
```

> If `pip` is not found, install Python from https://python.org (check "Add to PATH" during install).

### 3. GitHub auth
The script clones via HTTPS. Make sure you're authenticated - easiest way is [GitHub CLI](https://cli.github.com):

```powershell
winget install GitHub.cli
gh auth login
```

## Setup

Open `migrate-to-mono.sh` and fill in the **CONFIG block** at the top:

```bash
MONO_REPO_PATH="/c/Users/Saar/Desktop/MilestoneZero/mono-test"
MONO_REPO_NAME="mono"
PUSH_TARGET="https://github.com/your-org/mono.git"

REPOS=(
    "back|https://github.com/your-org/back|main"
    "front|https://github.com/your-org/front|main"
    "llm|https://github.com/your-org/llm|main"
    "agent|https://github.com/your-org/agent|main"
)
```

- `Name` - the subfolder name under `apps/`
- `Url` - full GitHub HTTPS URL
- `Branch` - the branch to pull (usually `main` or `master`)

## Running the Script

Open **Git Bash** and run:

```bash
cd /c/Users/Saar/Desktop/MilestoneZero/mono-test
bash migrate-to-mono.sh
```

## What the Script Does (per repo)

1. Clones the GitHub repo into a temp folder
2. **Immediately removes `origin`** from the clone - your original repos cannot be modified
3. Rewrites all commit history so file paths are prefixed with `apps/<name>/`
4. Merges the rewritten history into the monorepo
5. Deletes the temp folder

## Safety

- Your original GitHub repos are **never written to** - `git clone` is a read operation
- Origin is stripped from each clone before any changes are made
- The script validates your config before touching anything
- If a merge conflict occurs, the script stops and tells you exactly how to resolve it, then you can re-run (already-merged repos are skipped via existing commits)

## After Migration

### Inspect the history
```powershell
# All commits from all repos, newest first
git log --oneline

# Only commits that touched the back app
git log --oneline apps/back/

# Visual branch graph
git log --oneline --graph --all
```

### Push to a new GitHub remote
```powershell
git remote add origin https://github.com/your-org/mono
git push -u origin main
```

### Install dependencies
```powershell
npm install
```
This installs all workspace packages and links them together.

### Run a script across all apps
```powershell
npm run build --workspaces --if-present
```

## Adopting Turborepo (Optional)

The `turbo.json` scaffold is already in place. When you're ready:

```powershell
npm install turbo --save-dev
npx turbo build    # builds all apps in parallel, with caching
npx turbo dev      # runs dev servers in parallel
```

Turborepo will cache build outputs - if nothing changed in `front/`, it won't rebuild it. This gets valuable in CI.

## Troubleshooting

**`git filter-repo: command not found`**
Run `pip install git-filter-repo` and try again.

**`git clone` fails with auth error**
Run `gh auth login` or configure a [personal access token](https://github.com/settings/tokens).

**Merge conflict**
Follow the instructions printed by the script, resolve the conflict, then re-run.

**Branch not found**
Change `Branch = "main"` to `Branch = "master"` (or whatever your default branch is) for the affected repo.
