#!/usr/bin/env bash
set -euo pipefail

# --- Configuration ---
DAYS="${1:-7}"
shift 2>/dev/null || true
REPOS=("$@")

if [[ ${#REPOS[@]} -eq 0 ]]; then
  echo "Usage: $0 <days> <owner/repo> [owner/repo ...]"
  echo "Example: $0 7 cli/cli astral-sh/ruff"
  exit 1
fi

SINCE=$(date -d "${DAYS} days ago" +%Y-%m-%dT00:00:00Z 2>/dev/null \
     || date -v-${DAYS}d +%Y-%m-%dT00:00:00Z)  # GNU/macOS compat
SINCE_SHORT=${SINCE%%T*}

# Output directory for reports
REPORT_DIR="$(pwd)/reports"
mkdir -p "$REPORT_DIR"

# Check for required tools
for cmd in gh jq claude; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: '$cmd' is required but not found in PATH." >&2
    exit 1
  fi
done

# Returns true if the PR author/title looks like a dependency update
is_dep_pr() {
  local author="$1" title="$2" labels="${3:-}"
  [[ "$author" == "dependabot"* || "$author" == "renovate"* \
    || "$author" == "app/dependabot" || "$author" == "app/renovate" \
    || "$labels" == *"dependencies"* \
    || "$title" =~ ^[Bb]ump\  || "$title" =~ ^[Uu]pdate\  && "$title" =~ (from|to)[[:space:]] \
    || "$title" =~ ^chore\(deps\) ]]
}

# Fetches detailed PR info (body + comments + review comments), truncated
fetch_pr_detail() {
  local repo="$1" number="$2"
  local detail=""

  # PR body
  local body
  body=$(gh pr view "$number" --repo "$repo" --json body --jq '.body' 2>/dev/null || echo "")
  detail+="PR Description:
${body:0:2000}

"

  # Issue-style comments
  local comments
  comments=$(gh api "repos/${repo}/issues/${number}/comments?per_page=30" \
    --jq '.[] | "**@\(.user.login):** \(.body[0:500])"' 2>/dev/null || echo "")
  if [[ -n "$comments" ]]; then
    detail+="Comments:
${comments:0:4000}

"
  fi

  # Review comments (inline code review)
  local reviews
  reviews=$(gh api "repos/${repo}/pulls/${number}/comments?per_page=30" \
    --jq '.[] | "**@\(.user.login)** on \(.path):\(.line // .original_line): \(.body[0:500])"' 2>/dev/null || echo "")
  if [[ -n "$reviews" ]]; then
    detail+="Review Comments:
${reviews:0:4000}

"
  fi

  echo "$detail"
}

# Fetches detailed issue info (body + comments), truncated
fetch_issue_detail() {
  local repo="$1" number="$2"
  local detail=""

  local body
  body=$(gh issue view "$number" --repo "$repo" --json body --jq '.body' 2>/dev/null || echo "")
  detail+="Issue Description:
${body:0:2000}

"

  local comments
  comments=$(gh api "repos/${repo}/issues/${number}/comments?per_page=30" \
    --jq '.[] | "**@\(.user.login):** \(.body[0:500])"' 2>/dev/null || echo "")
  if [[ -n "$comments" ]]; then
    detail+="Comments:
${comments:0:4000}

"
  fi

  echo "$detail"
}

for REPO in "${REPOS[@]}"; do
  # Normalize repo name for filename (e.g. "cli/cli" -> "cli-cli")
  REPO_NORMALIZED="${REPO//\//-}"

  REPORT_FILE="${REPORT_DIR}/${REPO_NORMALIZED}.md"

  >&2 echo "Processing ${REPO}..."

  {
  echo "# Repository Activity Report: ${REPO}"
  echo "**Period:** last ${DAYS} days (since ${SINCE_SHORT})"
  echo ""

  # Accumulate context for the AI summary
  SUMMARY_CONTEXT=""

  # --- Merged PRs ---
  echo "### Merged Pull Requests"
  echo ""

  MERGED_JSON=$(gh pr list --repo "$REPO" --state merged \
    --search "merged:>=${SINCE_SHORT}" \
    --json number,title,author,mergedAt,labels,url \
    --limit 200 2>/dev/null || echo "[]")

  DEP_COUNT=0
  REGULAR_COUNT=0

  while IFS= read -r pr; do
    [[ -z "$pr" || "$pr" == "null" ]] && continue
    NUMBER=$(echo "$pr" | jq -r '.number')
    TITLE=$(echo "$pr" | jq -r '.title')
    AUTHOR=$(echo "$pr" | jq -r '.author.login')
    URL=$(echo "$pr" | jq -r '.url')
    LABELS=$(echo "$pr" | jq -r '[.labels[].name] | join(",")')

    if is_dep_pr "$AUTHOR" "$TITLE" "$LABELS"; then
      ((DEP_COUNT++)) || true
    else
      ((REGULAR_COUNT++)) || true
      echo "- [#${NUMBER}](${URL}) ${TITLE} — @${AUTHOR}"

      DETAIL=$(fetch_pr_detail "$REPO" "$NUMBER")
      SUMMARY_CONTEXT+="
--- MERGED PR #${NUMBER}: ${TITLE} (by @${AUTHOR}) ---
${DETAIL}
"
    fi
  done < <(echo "$MERGED_JSON" | jq -c '.[]')

  if [[ $REGULAR_COUNT -eq 0 ]]; then
    echo "_No non-dependency PRs merged._"
  fi
  if [[ $DEP_COUNT -gt 0 ]]; then
    echo ""
    echo "_+ ${DEP_COUNT} dependency update(s) merged (dependabot/renovate/etc.)_"
  fi
  echo ""

  # --- Active (open) PRs with recent discussion ---
  echo "### Active Pull Requests (with recent activity)"
  echo ""

  ACTIVE_JSON=$(gh pr list --repo "$REPO" --state open \
    --search "updated:>=${SINCE_SHORT}" \
    --json number,title,author,comments,reviews,url,updatedAt \
    --limit 100 2>/dev/null || echo "[]")

  ACTIVE_COUNT=0
  ACTIVE_DEP_COUNT=0
  while IFS= read -r pr; do
    [[ -z "$pr" || "$pr" == "null" ]] && continue
    NUMBER=$(echo "$pr" | jq -r '.number')
    TITLE=$(echo "$pr" | jq -r '.title')
    AUTHOR=$(echo "$pr" | jq -r '.author.login')
    URL=$(echo "$pr" | jq -r '.url')
    COMMENTS=$(echo "$pr" | jq -r '.comments | length')
    REVIEWS=$(echo "$pr" | jq -r '.reviews | length')
    ACTIVITY=$((COMMENTS + REVIEWS))

    if is_dep_pr "$AUTHOR" "$TITLE"; then
      ((ACTIVE_DEP_COUNT++)) || true
      continue
    fi

    ((ACTIVE_COUNT++)) || true
    echo "- [#${NUMBER}](${URL}) ${TITLE} — @${AUTHOR} (${ACTIVITY} comment/review events)"

    DETAIL=$(fetch_pr_detail "$REPO" "$NUMBER")
    SUMMARY_CONTEXT+="
--- ACTIVE PR #${NUMBER}: ${TITLE} (by @${AUTHOR}) ---
${DETAIL}
"
  done < <(echo "$ACTIVE_JSON" | jq -c '.[]')

  if [[ $ACTIVE_COUNT -eq 0 ]]; then
    echo "_No active non-dependency PRs with recent discussion._"
  fi
  if [[ $ACTIVE_DEP_COUNT -gt 0 ]]; then
    echo ""
    echo "_+ ${ACTIVE_DEP_COUNT} open dependency update PR(s) with recent activity_"
  fi
  echo ""

  # --- Issues ---
  echo "### Issues (opened or updated)"
  echo ""

  ISSUES_JSON=$(gh issue list --repo "$REPO" \
    --search "updated:>=${SINCE_SHORT}" \
    --json number,title,author,labels,url,state,comments \
    --limit 100 2>/dev/null || echo "[]")

  ISSUE_COUNT=0
  while IFS= read -r issue; do
    [[ -z "$issue" || "$issue" == "null" ]] && continue
    NUMBER=$(echo "$issue" | jq -r '.number')
    TITLE=$(echo "$issue" | jq -r '.title')
    AUTHOR=$(echo "$issue" | jq -r '.author.login')
    URL=$(echo "$issue" | jq -r '.url')
    STATE=$(echo "$issue" | jq -r '.state')
    COMMENTS=$(echo "$issue" | jq -r '.comments | length')

    STATE_ICON="open"
    [[ "$STATE" == "CLOSED" ]] && STATE_ICON="closed"

    ((ISSUE_COUNT++)) || true
    echo "- [#${NUMBER}](${URL}) ${TITLE} — @${AUTHOR} [${STATE_ICON}, ${COMMENTS} comments]"

    DETAIL=$(fetch_issue_detail "$REPO" "$NUMBER")
    SUMMARY_CONTEXT+="
--- ISSUE #${NUMBER} (${STATE_ICON}): ${TITLE} (by @${AUTHOR}) ---
${DETAIL}
"
  done < <(echo "$ISSUES_JSON" | jq -c '.[]')

  if [[ $ISSUE_COUNT -eq 0 ]]; then
    echo "_No recent issue activity._"
  fi
  echo ""

  # --- Notable commits on default branch (not from PRs) ---
  echo "### Direct commits to default branch"
  echo ""

  COMMITS_JSON=$(gh api "repos/${REPO}/commits?since=${SINCE}&per_page=50" 2>/dev/null || echo "[]")

  DIRECT_COUNT=0
  while IFS= read -r commit; do
    [[ -z "$commit" || "$commit" == "null" ]] && continue
    MSG=$(echo "$commit" | jq -r '.commit.message' | head -1)
    SHA=$(echo "$commit" | jq -r '.sha' | cut -c1-7)
    AUTHOR=$(echo "$commit" | jq -r '.author.login // .commit.author.name')
    URL=$(echo "$commit" | jq -r '.html_url')

    # Skip merge commits and PR-associated commits
    [[ "$MSG" =~ ^Merge\ pull\ request ]] && continue
    [[ "$MSG" =~ ^Merge\ branch ]] && continue

    ((DIRECT_COUNT++)) || true
    echo "- [\`${SHA}\`](${URL}) ${MSG} — @${AUTHOR}"

    SUMMARY_CONTEXT+="
--- COMMIT ${SHA}: ${MSG} (by @${AUTHOR}) ---
"
  done < <(echo "$COMMITS_JSON" | jq -c '.[]')

  if [[ $DIRECT_COUNT -eq 0 ]]; then
    echo "_No direct commits (all changes via PRs)._"
  fi
  echo ""

  # --- AI Summary ---
  if [[ -n "$SUMMARY_CONTEXT" ]]; then
    echo "### Summary"
    echo ""

    PROMPT="You are summarizing recent activity in the GitHub repository '${REPO}' for the past ${DAYS} days.

Below is detailed information about merged PRs, active PRs, issues, and direct commits gathered from the repository. Generate a concise summary covering:

1. **Key changes shipped** — What notable features, fixes, or improvements were merged? Describe the substance, not just PR titles.
2. **Active discussions** — What are the open PRs and issues being actively discussed? What are the key points of debate or blockers?
3. **Trends & takeaways** — Any patterns worth noting (e.g., area of the codebase getting a lot of attention, recurring themes in issues, etc.)

Keep the summary concise (a few short paragraphs). Use markdown formatting. Do not include a heading — just the summary text. Do not repeat the raw PR/issue listings.

--- BEGIN REPOSITORY ACTIVITY DATA ---
${SUMMARY_CONTEXT}
--- END REPOSITORY ACTIVITY DATA ---"

    claude -p "$PROMPT" 2>/dev/null || echo "_Failed to generate AI summary._"
    echo ""
  fi

  echo "---"
  echo "_Report generated on $(date +%Y-%m-%d)_"

  } > "$REPORT_FILE"

  >&2 echo "  Written: ${REPORT_FILE}"

done

>&2 echo "All reports saved to ${REPORT_DIR}/"
