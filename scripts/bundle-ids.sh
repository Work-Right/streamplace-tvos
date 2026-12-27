# Sourced by scripts/sim.sh and infra/node.sh. Sets TV_BUNDLE_ID and
# COMPANION_BUNDLE_ID from SP_BUNDLE_PREFIX, read the way Xcode reads it:
# Config/Local.xcconfig (gitignored) overrides Config/Base.xcconfig.
_sp_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
_sp_prefix_from() {
  [[ -f "$1" ]] || return 0
  sed -n 's/^[[:space:]]*SP_BUNDLE_PREFIX[[:space:]]*=[[:space:]]*\([A-Za-z0-9.-]*\).*/\1/p' "$1" | tail -n 1
}
SP_BUNDLE_PREFIX="${SP_BUNDLE_PREFIX:-$(_sp_prefix_from "$_sp_root/Config/Local.xcconfig")}"
SP_BUNDLE_PREFIX="${SP_BUNDLE_PREFIX:-$(_sp_prefix_from "$_sp_root/Config/Base.xcconfig")}"
SP_BUNDLE_PREFIX="${SP_BUNDLE_PREFIX:-com.workright.oxbow}"
TV_BUNDLE_ID="$SP_BUNDLE_PREFIX.tv"
COMPANION_BUNDLE_ID="$SP_BUNDLE_PREFIX.companion"
unset _sp_root
