#!/usr/bin/env bash
# muster/lib/core/app_verify.sh — App file integrity verification

# ── Manifest paths ──

_APP_MANIFEST="${MUSTER_ROOT}/.muster.manifest"
_APP_MANIFEST_SIG="${MUSTER_ROOT}/.muster.manifest.sig"

# ── Tracked file patterns ──

_app_tracked_files() {
  local root="${MUSTER_ROOT:-.}"
  local files=()

  # Binaries
  for f in "$root"/bin/muster "$root"/bin/muster-mcp; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Core libs
  for f in "$root"/lib/core/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done
  # Assistant data (BYO system prompt + tool schemas)
  for f in "$root"/lib/core/assistant_prompt.md "$root"/lib/core/assistant_tools.json; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Command libs
  for f in "$root"/lib/commands/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # TUI libs
  for f in "$root"/lib/tui/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Skills libs
  for f in "$root"/lib/skills/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Agent libs
  for f in "$root"/lib/agent/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Hook templates (recursive — two levels deep)
  for f in "$root"/templates/hooks/*.sh "$root"/templates/hooks/*/*.sh "$root"/templates/hooks/*/*/*.sh; do
    [[ -f "$f" ]] && files[${#files[@]}]="${f#${root}/}"
  done

  # Installer
  [[ -f "$root/install.sh" ]] && files[${#files[@]}]="install.sh"

  local i=0
  while (( i < ${#files[@]} )); do
    printf '%s\n' "${files[$i]}"
    i=$(( i + 1 ))
  done
}

# ── Manifest generation ──

_app_manifest_generate() {
  local root="${MUSTER_ROOT:-.}"
  local manifest="${root}/.muster.manifest"

  # Get version from bin/muster
  local version=""
  if [[ -f "$root/bin/muster" ]]; then
    version=$(grep 'MUSTER_VERSION=' "$root/bin/muster" 2>/dev/null \
      | head -1 | sed 's/.*MUSTER_VERSION="//;s/".*//')
  fi

  local ts
  ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')

  local file_count=0
  local json_files=""
  local first=true

  while IFS= read -r relpath; do
    [[ -z "$relpath" ]] && continue
    local fullpath="$root/$relpath"
    [[ ! -f "$fullpath" ]] && continue

    local sha
    sha=$(shasum -a 256 "$fullpath" 2>/dev/null | cut -d' ' -f1)
    [[ -z "$sha" ]] && continue

    local size
    size=$(wc -c < "$fullpath" | tr -d ' ')

    # Escape JSON special chars in filename (\ and ")
    local safe_relpath
    safe_relpath=$(printf '%s' "$relpath" | sed 's/\\/\\\\/g;s/"/\\"/g')

    [[ "$first" == "true" ]] && first=false || json_files="${json_files},"
    json_files="${json_files}\"${safe_relpath}\":{\"sha256\":\"${sha}\",\"size\":${size}}"
    file_count=$(( file_count + 1 ))
  done < <(_app_tracked_files)

  printf '{"version":"%s","generated_at":"%s","file_count":%d,"files":{%s}}\n' \
    "$version" "$ts" "$file_count" "$json_files" > "$manifest"
  chmod 644 "$manifest"
}

# ── Manifest signing ──

_app_manifest_sign() {
  [[ ! -f "$_APP_MANIFEST" ]] && return 1

  # Ensure keypair exists
  _payload_ensure_keypair || return 1

  local sig
  sig=$(payload_sign "$_APP_MANIFEST")
  [[ -z "$sig" ]] && return 1

  printf '%s' "$sig" > "$_APP_MANIFEST_SIG"
  chmod 644 "$_APP_MANIFEST_SIG"
}

# ── Quick verify (signature only — no file hashing) ──

_app_verify_quick() {
  # No manifest → dev install, pass
  [[ ! -f "$_APP_MANIFEST" ]] && return 0

  # No signature → fail (manifest exists but unsigned)
  [[ ! -f "$_APP_MANIFEST_SIG" ]] && return 1

  # No pubkey → signing not configured, pass
  [[ ! -f "$_PAYLOAD_PUBKEY" ]] && return 0

  local sig
  sig=$(cat "$_APP_MANIFEST_SIG" 2>/dev/null)
  [[ -z "$sig" ]] && return 1

  payload_verify "$_APP_MANIFEST" "$sig" "$_PAYLOAD_PUBKEY"
}

# ── Full verify (re-hash every file) ──

# Result counters (set after _app_verify_full runs)
_APP_VERIFY_PASS=0
_APP_VERIFY_TAMPERED=0
_APP_VERIFY_MISSING=0
_APP_VERIFY_EXTRA=0
_APP_VERIFY_VERSION=""
_APP_VERIFY_FILE_COUNT=0

# Per-file results: parallel arrays
_APP_VERIFY_FILES=()
_APP_VERIFY_RESULTS=()

_app_verify_full() {
  local root="${MUSTER_ROOT:-.}"
  _APP_VERIFY_PASS=0
  _APP_VERIFY_TAMPERED=0
  _APP_VERIFY_MISSING=0
  _APP_VERIFY_EXTRA=0
  _APP_VERIFY_FILES=()
  _APP_VERIFY_RESULTS=()

  [[ ! -f "$_APP_MANIFEST" ]] && return 1

  # Verify signature if sig exists
  local sig_ok=true
  if [[ -f "$_APP_MANIFEST_SIG" && -f "$_PAYLOAD_PUBKEY" ]]; then
    if ! _app_verify_quick; then
      sig_ok=false
    fi
  fi

  # Parse manifest — use jq if available, fallback to grep/sed
  local manifest_json
  manifest_json=$(cat "$_APP_MANIFEST" 2>/dev/null)
  [[ -z "$manifest_json" ]] && return 1

  # Extract version
  if command -v jq >/dev/null 2>&1; then
    _APP_VERIFY_VERSION=$(printf '%s' "$manifest_json" | jq -r '.version // ""' 2>/dev/null)
    _APP_VERIFY_FILE_COUNT=$(printf '%s' "$manifest_json" | jq -r '.file_count // 0' 2>/dev/null)
  else
    _APP_VERIFY_VERSION=$(printf '%s' "$manifest_json" | sed 's/.*"version":"\([^"]*\)".*/\1/')
    _APP_VERIFY_FILE_COUNT=$(printf '%s' "$manifest_json" | sed 's/.*"file_count":\([0-9]*\).*/\1/')
  fi

  # "sha<TAB>path" for every manifest entry (one jq call, not one per file)
  local pairs=""
  if command -v jq >/dev/null 2>&1; then
    pairs=$(printf '%s' "$manifest_json" | jq -r '.files | to_entries[] | "\(.value.sha256 // "")\t\(.key)"' 2>/dev/null)
  else
    pairs=$(printf '%s' "$manifest_json" \
      | grep -o '"[^"]*":{"sha256":"[a-f0-9]*"' \
      | sed 's/^"\([^"]*\)":{"sha256":"\([a-f0-9]*\)"/\2	\1/')
  fi

  # Hash every present file in one shasum -c run
  local check_input="" relpath sha nl=$'\n'
  while IFS=$'\t' read -r sha relpath; do
    [[ -z "$relpath" || -z "$sha" ]] && continue
    [[ -f "$root/$relpath" ]] && check_input="${check_input}${sha}  ${relpath}${nl}"
  done <<< "$pairs"
  local ok_list="$nl"
  if [[ -n "$check_input" ]]; then
    local line
    while IFS= read -r line; do
      [[ "$line" == *": OK" ]] && ok_list="${ok_list}${line%: OK}${nl}"
    done < <(cd "$root" && printf '%s' "$check_input" | shasum -a 256 -c 2>/dev/null)
  fi

  # Results in manifest order
  local expected_list="$nl"
  while IFS=$'\t' read -r sha relpath; do
    [[ -z "$relpath" ]] && continue
    expected_list="${expected_list}${relpath}${nl}"
    _APP_VERIFY_FILES[${#_APP_VERIFY_FILES[@]}]="$relpath"
    if [[ ! -f "$root/$relpath" ]]; then
      _APP_VERIFY_RESULTS[${#_APP_VERIFY_RESULTS[@]}]="missing"
      _APP_VERIFY_MISSING=$(( _APP_VERIFY_MISSING + 1 ))
    elif [[ -n "$sha" && "$ok_list" == *"${nl}${relpath}${nl}"* ]]; then
      _APP_VERIFY_RESULTS[${#_APP_VERIFY_RESULTS[@]}]="pass"
      _APP_VERIFY_PASS=$(( _APP_VERIFY_PASS + 1 ))
    else
      # Wrong hash, or no hash in the manifest
      _APP_VERIFY_RESULTS[${#_APP_VERIFY_RESULTS[@]}]="tampered"
      _APP_VERIFY_TAMPERED=$(( _APP_VERIFY_TAMPERED + 1 ))
    fi
  done <<< "$pairs"

  # Files muster ships that the manifest doesn't list
  while IFS= read -r relpath; do
    [[ -z "$relpath" ]] && continue
    if [[ "$expected_list" != *"${nl}${relpath}${nl}"* ]]; then
      _APP_VERIFY_FILES[${#_APP_VERIFY_FILES[@]}]="$relpath"
      _APP_VERIFY_RESULTS[${#_APP_VERIFY_RESULTS[@]}]="extra"
      _APP_VERIFY_EXTRA=$(( _APP_VERIFY_EXTRA + 1 ))
    fi
  done < <(_app_tracked_files)

  # Return failure if any issues
  if (( _APP_VERIFY_TAMPERED > 0 || _APP_VERIFY_MISSING > 0 )) || [[ "$sig_ok" == "false" ]]; then
    return 1
  fi
  return 0
}

# ── Report ──

_app_verify_report() {
  local i=0
  while (( i < ${#_APP_VERIFY_FILES[@]} )); do
    local relpath="${_APP_VERIFY_FILES[$i]}"
    local result="${_APP_VERIFY_RESULTS[$i]}"

    case "$result" in
      pass)
        printf '  %b✓%b %s\n' "${GREEN}" "${RESET}" "$relpath"
        ;;
      tampered)
        printf '  %b✗%b %s %b— tampered%b\n' "${RED}" "${RESET}" "$relpath" "${RED}" "${RESET}"
        ;;
      missing)
        printf '  %b✗%b %s %b— missing%b\n' "${RED}" "${RESET}" "$relpath" "${RED}" "${RESET}"
        ;;
      extra)
        printf '  %b!%b %s %b— not in manifest%b\n' "${YELLOW}" "${RESET}" "$relpath" "${YELLOW}" "${RESET}"
        ;;
    esac

    i=$(( i + 1 ))
  done

  echo ""
  if (( _APP_VERIFY_TAMPERED > 0 || _APP_VERIFY_MISSING > 0 )); then
    printf '  %bFAIL%b — %d passed, %d tampered, %d missing' \
      "${RED}" "${RESET}" "$_APP_VERIFY_PASS" "$_APP_VERIFY_TAMPERED" "$_APP_VERIFY_MISSING"
    (( _APP_VERIFY_EXTRA > 0 )) && printf ', %d extra' "$_APP_VERIFY_EXTRA"
    printf '\n'
  else
    printf '  %bPASS%b — all %d files verified' "${GREEN}" "${RESET}" "$_APP_VERIFY_PASS"
    (( _APP_VERIFY_EXTRA > 0 )) && printf ' (%d extra not in manifest)' "$_APP_VERIFY_EXTRA"
    printf '\n'
  fi
}
