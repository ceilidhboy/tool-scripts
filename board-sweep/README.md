# board-sweep

Moves project cards whose PR or issue has been merged or closed into the terminal column, so a
Projects board stops claiming work is still in flight.

Dry run by default; nothing is written until you pass `--apply`.

## Install

```bash
./install.sh            # symlinks board-sweep into ~/.local/bin
```

## Use

```bash
board-sweep                                  # dry run on the House of Smith review queue (project 13)
board-sweep --apply                          # move them
board-sweep --owner Socially-Free --project 12 --done-option Done
```

Options:

| Flag | Default | Meaning |
|---|---|---|
| `--owner` | `Socially-Free` | organisation that owns the project |
| `--project` | `13` | project number, i.e. the last part of `/projects/<n>` |
| `--done-option` | `Merged or closed` | the Status option that means terminal |
| `--apply` | off | actually write; without it, only report |

## What it counts as stale

A card is stale when its linked content — a pull request or an issue — is `MERGED` or `CLOSED`,
and the card's Status is not already the terminal option. Cards already there are left alone,
so the command is idempotent and safe to run on a cron or by habit.

Draft-issue cards carrying no linked content are skipped.

## Why it exists

GitHub does not move a Projects card when its PR merges. Until a GitHub App or poller does it,
the board drifts: merged PRs keep sitting in "Queued for review" and inflate the queue. One
command at the start of a session keeps it honest.

## Requirements

- `gh` authenticated, with the `project` scope (`gh auth refresh -s project`)
- `python3` (standard library only)
