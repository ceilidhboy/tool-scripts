# worktree-setup

Automates Laravel worktree setup after `git worktree add`.

## Scripts

### `gaw`

Wrapper around `git worktree add`. Creates the worktree and immediately
runs `setup-worktree` from it.

```
gaw feat/new-feature              # path only — branch name matches path
gaw develop main                  # path + explicit branch
gaw --detach feat/experiment HEAD~3  # flags pass through to git
```

Arguments are split three ways: `gaw`'s own flags (`--init`, `--help`), the
setup flags (everything in `GAW_SETUP_FLAGS`, defined once in `worktree-lib`),
and everything else — git's own flags plus the positionals — which goes
verbatim to `git worktree add`. The path argument is extracted to determine
where to cd to for the setup step.

Unknown flags fall through to git, which rejects anything it does not
recognise, so a misrouted flag fails loudly instead of being ignored.

### `post-merge-relink`

Re-links a worktree's hardlinked `vendor/` after a merge, pull or rebase
changes `composer.lock`.

```
post-merge-relink                 # current directory
post-merge-relink /path/to/wt     # specific worktree
```

Hardlinks bind to inodes. When the source worktree runs `composer install`
after a lock change, child worktrees' `vendor/` keeps pointing at orphaned
inodes — stale autoload maps and confusing "class not found" errors.

The script relinks whenever it is asked to. It deliberately does not try to
work out *by itself* whether a relink is needed, because there is no reliable
local record of which lock a vendor tree was installed from: composer writes
its `content-hash` into `composer.lock` only, not into
`vendor/composer/installed.json`. The tempting substitute — comparing this
worktree's lock against the source worktree's lock — is actively wrong, since
the two are identical immediately after merging the source in, which is
exactly when the hardlinks have gone stale. The caller supplies the evidence:
the hook's `git diff` check is the gate.

### Automatic relinking (git hooks)

`gaw --init` installs three hooks into `.bare/hooks/`:

- `post-merge` — after `git merge` / `git pull`
- `post-rewrite` — after `git rebase` / commit rewrites
- `reference-transaction` — refuses to create a branch from `develop` or `staging`

Worktrees share the bare repo's hooks directory, so one install covers every
worktree in the bundle, and every tool that runs git — Claude Code, another
agent, a person's shell — whatever drove the command. Both of the first two run
the same body (`hooks/relink-vendor-if-lock-changed`), which gates on one
cheap check. For `post-merge` it compares the merge result with the pre-merge
tip:

```
git diff --name-only HEAD@{1} HEAD | grep -qx composer.lock
```

For `post-rewrite` (`amend` or `rebase`) it uses the last old/new commit pair
git supplies on stdin instead, because a rebase's finish reflog entry points
at HEAD itself and `HEAD@{1}` equals `HEAD`. It relinks when `composer.lock`
differs between that old tip and HEAD, or when any rewritten commit touched
`composer.lock`. Only a changed `composer.lock` can invalidate `vendor/`, so any other merge costs one `git diff` and nothing
else. The hook exits silently when `post-merge-relink` is not on `PATH`
(a fresh clone on another machine).

### Never a branch from develop or staging (git hook)

`reference-transaction` runs `hooks/forbid-branch-base`. It aborts the ref
update that would create the branch, so the branch never exists — the only
hook git offers that can refuse a branch rather than report one after the fact.

`develop` is a collection branch, never a base: a ticket branch is cut from
`master`, a `saga/*` branch, or a branch stacked on one. Git tells the hook
which commit the new branch points at, not which ref was named, so the rule is
stated over commits:

> a new branch is refused when its commits come from `develop` or `staging`
> and it is not reachable from `master`, `main` or a `saga/*` branch

That refuses `git checkout -b feat/x develop`, `git branch feat/x develop`,
`git worktree add -b feat/x path develop` and `gaw -b feat/x path develop`
(also via `origin/develop`, and while standing on `develop`), while a cut from
`master`, a `saga/*` branch or a stacked ticket branch passes. `develop` and
`master` pointing at the same commit passes too — there is nothing
`develop`-only to carry.

Only `master`, `main` and the `saga/*` branches count as an allowed base — not
any other branch. A branch made from `develop` contains `develop`'s commit, so
accepting any branch would let one old `develop`-based branch exempt every
later cut from `develop`.

Only branch creation is checked, so commits, merges, fetches and pulls cost
nothing. Escape hatch: `ALLOW_BRANCH_BASE=1 git checkout -b x develop`.

A refused `git checkout -b` / `git switch -c` puts the working tree back too:
git moves the index and files to the new base *before* it creates the ref, so
aborting the ref would otherwise leave HEAD on the old branch with develop's
files staged. The hook undoes that switch (`git reset --merge HEAD`) whenever
the index is exactly the commit it refused — unstaged local edits survive.
`git branch` and `git worktree add -b` need no repair: they change nothing
before the ref is written.

#### Husky bundles

See [docs/husky-and-the-branch-guard.md](docs/husky-and-the-branch-guard.md)
for the full picture: how `install.sh`, `npm install` and `gaw --init` differ,
the `init.sh` per-hook rule, and the plain-clone case.

When the bundle is on Husky, `.bare/hooks/` is not where git looks: Husky's
`npm install` sets `core.hooksPath` in the bare repo's config to `.husky/_`,
and git then looks nowhere else. That setting is rewritten on every install,
so the fix is not to fight it. Instead the guard is linked into **each
worktree's** `.husky/_/reference-transaction` (Husky's hooks dir is per
worktree, because the path is relative):

- `gaw --init` links it into every worktree in the bundle;
- `setup-worktree` links it into a new worktree, so `gaw <path>` leaves the
guard in place from day one.

Husky regenerates `.husky/_` on every install but writes only its own fourteen
stub names and never deletes what it does not know, so the link survives — and
it sits beside them, so `lint-staged` and any repo-tracked `.husky/<hook>`
keep firing. `core.hooksPath` is left on Husky.

Package sharing hardlinks `node_modules`, so npm's `prepare` script never runs
in a new worktree and Husky's stubs would be missing. When `.husky/` and
`node_modules/.bin/husky` both exist, `setup-worktree` runs Husky itself before
linking the guard, so the stubs are regenerated in the new worktree.

#### Relink hooks in a Husky bundle

Husky writes its own `post-merge` and `post-rewrite` stubs into `.husky/_` on
every install, so a link there would be replaced. A Husky repo therefore
carries tracked `.husky/post-merge` and `.husky/post-rewrite` files that call
`relink-vendor-if-lock-changed` — `install.sh` links that command into
`~/.local/bin`, and the Husky stub runs `.husky/<hook>` when the file exists.

### `worktree-lib`

Sourced, not executed. Single source of truth for the two questions shared by
`setup-worktree` and `post-merge-relink`:

- `find_bundle_root <dir>` — asks git for the worktree's *common* git dir, which
  in a bare-repo workspace is the `.bare/` directory itself, so its parent is
  the bundle root. That works even for a worktree created outside the bundle
  (`gaw -b feat/x ../elsewhere`), where walking up would find nothing. Falls
  back to walking up for non-git directories or a plain clone inside a bundle.
  Nothing assumes the bundle root is the project root, or that a worktree is
  one — or any — fixed number of levels below it.
- `find_peer_worktree <bundle>` — the worktree to hardlink packages from: the
  first of `master`, `develop` whose `vendor/` is a real directory containing
  `autoload.php`.

### `setup-worktree`

Standalone setup logic that can be run from any existing worktree root.

```
setup-worktree                            # auto-detect frontend
setup-worktree --dry-run                  # preview without executing
setup-worktree --bun                      # force bun install
setup-worktree --npm                      # force npm install
setup-worktree --no-frontend              # skip frontend deps
setup-worktree /path/to/worktree          # run from a specific path
setup-worktree --no-ceremony /path/to/wt  # packages only (no env/MCP/Serena/artisan)
```

### Review / CI worktrees

`--no-ceremony` (alias `--review`) runs the package step and nothing else. It skips the
`.env` symlink, `.mcp.json`, `.serena`, `storage:link`, `key:generate` and the TIA
`skip-worktree` bits, so a worktree created for an automated job never inherits a
developer's environment nor mutates the git index. Packages are still hard-linked from
the master worktree; the composer reconcile is skipped with a warning when `composer`
is not on `PATH`.

### What it does

1. **Shares `.env`** across worktrees — symlinks from bundle root.
2. **Symlinks `.mcp.json`** from bundle root or master copy.
3. **Shares `.serena`** across worktrees (opt-out) — by default, creates a
   shared `.serena` at the bundle root and symlinks it into each worktree,
   seeding `project.yml` with `php`/`typescript`/`bash` and adding `/.serena`
   to `.gitignore`. Pass `--no-serena` or set `share_serena=false` in
   `~/.config/gaw/config` to disable.
4. **Manages packages** — hardlink-copies `vendor/` and `node_modules/` from an
   existing master/develop worktree, or performs a full install if no
   source is available.
5. **Bootstraps worktree autoload** — if the
   `ceilidhboy/laravel-worktree-autoload` package is installed, runs
   `php artisan worktree:init` to create `project_autoload.php`, which
   corrects autoloader paths when vendor is symlinked. Warns if the
   package is missing.
6. **Runs `php artisan storage:link`** if artisan exists.
7. **Generates application key** — prompts or auto-generates as needed.

### Per-user configuration

`setup-worktree` reads an optional per-user config file at
`~/.config/gaw/config` (key=value, one per line, `#` comments allowed). It is
read before CLI flags, so flags win. Supported keys:

```
share_serena=false  # disable sharing .serena at bundle root (default: share)
```

The file is optional and machine-local — team members who don't have it get
the default behaviour (no symlink).

### Assumptions

- The worktree is inside a Laravel project that uses a bare git repo
  structure (the project root contains `.bare/` and shared `.env`).
- Parent `.env` has a valid `APP_KEY` — no new key is generated (shared
  database).

## Install the scripts

```bash
cd ~/programming/tools/tool-scripts
./worktree-setup/install.sh
```

Creates symlinks in `~/.local/bin/`. Run `worktree-setup/uninstall.sh`
to remove them.

## Tests

Behaviour tests for `worktree-lib`, `post-merge-relink`, the git hooks and
`gaw --init`:

```bash
bash worktree-setup/tests/test.sh          # run; exit nonzero on failure
KEEP=1 bash worktree-setup/tests/test.sh   # keep the fixtures to inspect
```

Each test builds its own throwaway bare + worktree bundle under `mktemp -d`
(`tests/build.sh`), so no real project is touched — which matters, because
these tests delete `vendor/` trees and run merges. Relink decisions are
asserted against a private copy of the tooling whose `setup-worktree` is a
stub, so no real composer install runs. The fixtures use fake
`composer.lock` contents as a result.
