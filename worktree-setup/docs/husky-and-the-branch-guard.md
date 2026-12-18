# Husky, `install.sh`, and the branch guard

Husky, the installer and the branch guard do different jobs. Because each one
changes where Git looks for hooks, a Husky install can stop a hook that lives
somewhere else. This note shows the three mechanisms, the failure they can
cause, and the checks to run.

## The three mechanisms are separate

| Mechanism | What it does | Installed by |
|---|---|---|
| `npm install` / `bun install` | Runs Husky's `prepare` script. Writes the `.husky/_` stubs (14 hooks) and sets `core.hooksPath=.husky/_`. | The install itself |
| `bash tool-scripts/worktree-setup/install.sh` | **Only** symlinks five commands into `~/.local/bin`: `gaw`, `setup-worktree`, `update-tia-baseline`, `post-merge-relink`, `relink-vendor-if-lock-changed`. It writes no Git hooks and changes no repository configuration. | Run once on each machine |
| `gaw --init <bundle root>` | For a `.bare` **bundle**: links `reference-transaction`, `post-merge` and `post-rewrite` into `<bundle>/.bare/hooks/`. For a Husky bundle, also links the guard into each worktree's `.husky/_/reference-transaction`. | Run once for each bundle. **Run it again after a bundle changes to Husky.** |

`<bundle root>` is the directory that contains `.bare` (for example `.../src`).

## Husky hides hooks that are in other directories

When Husky is installed, it sets `core.hooksPath = .husky/_`. Git then looks
**only** in `.husky/_`. Two consequences follow:

- **A guard in `.bare/hooks/` stops without a message.** In a `.bare` bundle the
  branch-base guard is in `.bare/hooks/reference-transaction`. When a Husky PR
  merges and packages are installed, this guard stops until you run
  `gaw --init` on the bundle again. `gaw --init` keeps `core.hooksPath` on
  Husky and links the guard into each worktree's `.husky/_/`.

  Husky writes its 14 stubs again on each install, but it never writes a file
  named `reference-transaction`. Thus the guard link is safe.
  `setup-worktree` does the same for each new worktree. It also runs
  `node_modules/.bin/husky` first when `.husky/` and the binary are present.

- **Relink hooks in `.bare/hooks/` also stop.** These are `post-merge` and
  `post-rewrite`. In a Husky bundle, they work only if the repository has
  tracked `.husky/post-merge` and `.husky/post-rewrite` files. Those files call
  `relink-vendor-if-lock-changed`. The stub exits with code 0 when the command
  is absent. Thus a missing command does not fail a merge.

## Husky runs `init.sh` for one hook at a time

Husky's `.husky/_/h` helper does this, in this order:

```sh
s=$(dirname "$(dirname "$0")")/$n
[ ! -f "$s" ] && exit 0                     # no tracked .husky/<hook> -> stop here
...
i="${XDG_CONFIG_HOME:-$HOME/.config}/husky/init.sh"
[ -f "$i" ] && . "$i"                       # only reached when $s exists
```

A guard in `~/.config/husky/init.sh` runs for a hook only when the repository
has a tracked file `.husky/<hook>`. For example, a repository with only
`.husky/pre-commit` never runs `init.sh` for `pre-push`. A pre-push guard in
`init.sh` stops after Husky is installed. To keep it, add a tracked
`.husky/pre-push` file. A file that contains only comments is sufficient: it
exits with code 0 and runs no checks.

## Which procedure applies

- **Plain clone** (no `.bare`, no worktrees): `gaw --init` does not apply. It
  exits when `.bare/` is absent. There is no `.bare/hooks/` directory to hide.
  The hooks are in `.git/hooks` (or in the configured `core.hooksPath`). For a
  guard that runs from `~/.config/husky/init.sh`, add the matching tracked
  `.husky/<hook>` file.
- **`.bare` bundle**: `gaw --init` applies. Run it again on the bundle root
  after the bundle changes to Husky.

## Check after a Husky PR merges in a bundle

1. Confirm the configuration:

   ```sh
   git --git-dir=<bundle>/.bare config --get core.hooksPath
   # unset before Husky; .husky/_ after npm/bun install
   ls -la <bundle>/.bare/hooks/
   ```

2. Install the packages in the bundle, then run `gaw --init` on the bundle
   root. The command is idempotent:

   ```sh
   gaw --init <bundle root>
   ```

3. Verify that the guard runs in one worktree. Delete the probe branch after
   the test:

   ```sh
   cd <any worktree>
   git rev-parse --git-path hooks   # must be under .husky/_
   ls -la "$(git rev-parse --git-path hooks)/reference-transaction"
   git checkout -b probe-guard-check develop
   # expected: refused; branch does not exist; working tree unchanged
   git branch -D probe-guard-check   # only if the branch was created
   ```

   If the repository has no local `develop` branch, use `origin/develop`.

## Short version

- `install.sh` only symlinks commands into `~/.local/bin`.
- `npm install` / `bun install` runs Husky and sets `core.hooksPath` to
  `.husky/_`.
- `gaw --init` installs the branch guard in `.bare` bundles. Run it again
  after a bundle changes to Husky. Without this step, the old guard in
  `.bare/hooks/` is hidden and stops.
- In a plain clone, `gaw --init` does not apply. To keep a hook that runs from
  `init.sh`, add the matching tracked `.husky/<hook>` file.
