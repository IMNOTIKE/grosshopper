#!/usr/bin/env bash
# Publish the hub ./index.html and every *.html page in ./basefiles
# (including big-pickle.html) as one GitHub Pages site at the repository root.
# Source files are grouped in basefiles/; published URLs stay flat (/<name>.html).
#
# Requirements: gh CLI installed and authenticated (`gh auth login`).
# Usage:
#   ./publish-pages.sh                     # prompts/confirms defaults
#   ./publish-pages.sh my-user my-repo     # explicit repo
#   REPO_VISIBILITY=private ./publish-pages.sh

set -euo pipefail

# ====== Config (override via environment) ======
ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
BASE_DIR="${BASE_DIR:-$ROOT_DIR/basefiles}"
REPO_NAME="${2:-${REPO_NAME:-groshopper}}"
REPO_VISIBILITY="${REPO_VISIBILITY:-public}"   # public or private
BRANCH="${BRANCH:-main}"
PAGES_BRANCH="${PAGES_BRANCH:-gh-pages}"
COMMIT_MSG="${COMMIT_MSG:-Publish page chooser, OCR app and model pages to GitHub Pages}"

# Prefer an explicitly passed owner, then gh's authenticated user.
OWNER_ARG="${1:-${OWNER:-}}"

info() { printf '\033[0;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# ====== Preflight ======
command -v gh >/dev/null 2>&1 || die "gh CLI non trovato. Installalo da https://cli.github.com/"
gh auth status >/dev/null 2>&1 || die "gh non autenticato. Esegui: gh auth login"

if [[ -z "$OWNER_ARG" ]]; then
  OWNER="$(gh api user --jq .login 2>/dev/null || true)"
  [[ -n "$OWNER" ]] || die "Impossibile determinare l'utente GitHub. Passa l'owner come primo argomento."
else
  OWNER="$OWNER_ARG"
fi

[[ -d "$BASE_DIR" ]] || die "Cartella basefiles non trovata: $BASE_DIR"
[[ -f "$ROOT_DIR/index.html" ]] || die "index.html (hub) non trovato in $ROOT_DIR"
[[ -f "$BASE_DIR/big-pickle.html" ]] || die "big-pickle.html (app OCR) non trovato in $BASE_DIR"

# Collect pages: hub at the root + every OCR/model page in basefiles.
# Files are copied flat into the Pages root, so links like href="claude.html" work.
PAGES=("$ROOT_DIR/index.html")
while IFS= read -r -d '' f; do
  # Avoid overwriting the hub if a basefiles/index.html ever appears
  [[ "$(basename "$f")" == "index.html" ]] && continue
  PAGES+=("$f")
done < <(find "$BASE_DIR" -maxdepth 1 -type f -iname '*.html' -print0 | sort -z)

info "Utente GitHub: $OWNER"
info "Repository: $OWNER/$REPO_NAME ($REPO_VISIBILITY)"
info "Pagine da pubblicare (${#PAGES[@]}):"
for p in "${PAGES[@]}"; do
  printf '    - %s\n' "${p#$ROOT_DIR/}"
done

# ====== Create or reuse repo ======
if gh repo view "$OWNER/$REPO_NAME" >/dev/null 2>&1; then
  info "Repository esiste già, lo riutilizzo."
else
  info "Creo il repository privato/pubblico..."
  gh repo create "$OWNER/$REPO_NAME" \
    --"$REPO_VISIBILITY" \
    --source . \
    --push \
    --remote origin \
    --description "Eurospin barcode-free OCR shopping list + pages" \
    --homepage "https://${OWNER}.github.io/${REPO_NAME}/" \
    || die "Creazione repository fallita."
fi

# Ensure an origin remote exists even when repo pre-existed
if ! git -C "$ROOT_DIR" remote get-url origin >/dev/null 2>&1; then
  git -C "$ROOT_DIR" remote add origin "https://github.com/${OWNER}/${REPO_NAME}.git"
fi

# ====== Stage pages into a clean worktree ======
WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/groshopper-pages.XXXXXX")"
trap 'rm -rf "$WORKDIR"' EXIT

info "Preparo i file in $WORKDIR ..."
for p in "${PAGES[@]}"; do
  cp "$p" "$WORKDIR/$(basename "$p")"
done

# index.html is the hub/chooser at /; big-pickle.html is the OCR app.

cat > "$WORKDIR/README.md" <<EOF
# $REPO_NAME

GitHub Pages site published from the \`$PAGES_BRANCH\` branch.

## Pages
$(for p in "${PAGES[@]}"; do printf -- '- [%s](%s)\n' "$(basename "$p")" "$(basename "$p")"; done)
EOF

# ====== Build an isolated gh-pages commit ======
git -C "$WORKDIR" init -q -b "$PAGES_BRANCH"
git -C "$WORKDIR" config user.name "$(git -C "$ROOT_DIR" config user.name || echo 'GroShopper Bot')"
git -C "$WORKDIR" config user.email "$(git -C "$ROOT_DIR" config user.email || echo 'bot@users.noreply.github.com')"
git -C "$WORKDIR" add -A
git -C "$WORKDIR" commit -q -m "$COMMIT_MSG"

PAGES_SHA="$(git -C "$WORKDIR" rev-parse HEAD)"

# Push only the isolated commit history (no source files, just pages)
info "Pubblico il ramo $PAGES_BRANCH ..."
git -C "$WORKDIR" push -q --force "https://github.com/${OWNER}/${REPO_NAME}.git" "${PAGES_SHA}:refs/heads/${PAGES_BRANCH}" \
  || die "Push del ramo $PAGES_BRANCH fallito."

# Keep the local remote-tracking ref in sync for easy verification
git -C "$ROOT_DIR" fetch -q origin "$PAGES_BRANCH" || true

# ====== Configure GitHub Pages ======
info "Configuro GitHub Pages ..."
# PUT updates an existing Pages site; POST creates it if it does not exist yet.
# -F (not -f) is required so source[...] is sent as a nested JSON object.
if gh api \
  -X PUT \
  -H "Accept: application/vnd.github+json" \
  "/repos/${OWNER}/${REPO_NAME}/pages" \
  -F "source[branch]=${PAGES_BRANCH}" \
  -F 'source[path]=/' >/dev/null 2>&1; then
  :
else
  gh api \
    -X POST \
    -H "Accept: application/vnd.github+json" \
    "/repos/${OWNER}/${REPO_NAME}/pages" \
    -F "source[branch]=${PAGES_BRANCH}" \
    -F 'source[path]=/' >/dev/null 2>&1 \
    || warn "Configurazione Pages API non riuscita: controlla Settings > Pages nel repo."
fi

SITE_URL="https://${OWNER}.github.io/${REPO_NAME}/"
info "Fatto! Sito: $SITE_URL"
info "Pagine disponibili:"
for p in "${PAGES[@]}"; do
  printf '    %s%s\n' "$SITE_URL" "$(basename "$p")"
done
info "La build di GitHub Pages può richiedere 1-2 minuti."
