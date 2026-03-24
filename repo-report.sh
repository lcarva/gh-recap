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

echo "# Repository Activity Report"
echo "**Period:** last ${DAYS} days (since ${SINCE_SHORT})"
echo ""

for REPO in "${REPOS[@]}"; do
  echo "---"
  echo "## ${REPO}"
  echo ""

  # --- Merged PRs ---
  echo "### Merged Pull Requests"
  echo ""

  # Fetch merged PRs, split into dependency vs regular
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

    # Detect dependency update PRs (dependabot, renovate, or common label/title patterns)
    IS_DEP=false
    if [[ "$AUTHOR" == "dependabot"* || "$AUTHOR" == "renovate"* \
       || "$LABELS" == *"dependencies"* \
       || "$TITLE" =~ ^[Bb]ump\  || "$TITLE" =~ ^[Uu]pdate\  && "$TITLE" =~ (from|to)[[:space:]] \
       || "$TITLE" =~ ^chore\(deps\) ]]; then
      IS_DEP=true
    fi

    if $IS_DEP; then
      ((DEP_COUNT++)) || true
    else
      ((REGULAR_COUNT++)) || true
      echo "- [#${NUMBER}](${URL}) ${TITLE} — @${AUTHOR}"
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
  while IFS= read -r pr; do
    [[ -z "$pr" || "$pr" == "null" ]] && continue
    NUMBER=$(echo "$pr" | jq -r '.number')
    TITLE=$(echo "$pr" | jq -r '.title')
    AUTHOR=$(echo "$pr" | jq -r '.author.login')
    URL=$(echo "$pr" | jq -r '.url')
    COMMENTS=$(echo "$pr" | jq -r '.comments | length')
    REVIEWS=$(echo "$pr" | jq -r '.reviews | length')
    ACTIVITY=$((COMMENTS + REVIEWS))

    ((ACTIVE_COUNT++)) || true
    echo "- [#${NUMBER}](${URL}) ${TITLE} — @${AUTHOR} (${ACTIVITY} comment/review events)"
  done < <(echo "$ACTIVE_JSON" | jq -c '.[]')

  if [[ $ACTIVE_COUNT -eq 0 ]]; then
    echo "_No active PRs with recent discussion._"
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
  done < <(echo "$COMMITS_JSON" | jq -c '.[]')

  if [[ $DIRECT_COUNT -eq 0 ]]; then
    echo "_No direct commits (all changes via PRs)._"
  fi
  echo ""
done

echo "---"
echo "_Report generated on $(date +%Y-%m-%d)"
