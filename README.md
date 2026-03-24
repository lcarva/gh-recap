# gh-recap

Generate activity reports for GitHub repositories. Collects merged PRs, active PRs, issues, and direct commits from a configurable time window, then uses Claude to produce an AI-generated summary.

## Prerequisites

- [gh](https://cli.github.com/) (GitHub CLI, authenticated)
- [jq](https://jqlang.github.io/jq/)
- [claude](https://docs.anthropic.com/en/docs/claude-code) (Claude Code CLI)

## Usage

```bash
./gh-recap.sh <days> <owner/repo> [owner/repo ...]
```

**Example:**

```bash
./gh-recap.sh 7 cli/cli astral-sh/ruff
```

Reports are written to the `reports/` directory as Markdown files (e.g., `reports/cli-cli.md`).

## What's in a report

- **Merged Pull Requests** — non-dependency PRs merged in the period, with links and authors. Dependency update PRs (dependabot, renovate, etc.) are counted but collapsed.
- **Active Pull Requests** — open PRs with recent discussion, including comment/review counts.
- **Issues** — issues opened or updated in the period.
- **Direct commits** — commits pushed to the default branch outside of PRs.
- **AI Summary** — a Claude-generated narrative covering key changes shipped, active discussions, and trends.
