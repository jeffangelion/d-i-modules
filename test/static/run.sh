#!/usr/bin/env bash
# Static checks for the built udebs and the ISO injection tool.
set -euo pipefail
shopt -s nullglob

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"

info() { printf '== %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

tmp_dirs=()
cleanup() {
  local dir
  for dir in "${tmp_dirs[@]:-}"; do
    [[ -n "$dir" ]] && rm -rf "$dir"
  done
}
trap cleanup EXIT

command -v dpkg-deb >/dev/null || die "dpkg-deb is required"

udevs=()
if [[ -n "${UDEBS:-}" ]]; then
  read -ra udevs <<<"$UDEBS"
else
  mapfile -t udevs < <(find "$ROOT" -maxdepth 1 -type f -name '*.udeb' | sort)
fi
(( ${#udevs[@]} > 0 )) || die "no .udeb files found; build them first (make)"

for udeb in "${udevs[@]}"; do
  info "checking ${udeb##*/}"
  [[ -f "$udeb" ]] || die "missing $udeb"
  dpkg-deb -I "$udeb" >/dev/null
  dpkg-deb -c "$udeb" >/dev/null

  pkg=$(dpkg-deb -f "$udeb" Package)
  version=$(dpkg-deb -f "$udeb" Version)
  arch=$(dpkg-deb -f "$udeb" Architecture)
  section=$(dpkg-deb -f "$udeb" Section)
  menu=$(dpkg-deb -f "$udeb" Installer-Menu-Item)
  depends=$(dpkg-deb -f "$udeb" Depends)

  [[ -n "$pkg" ]] || die "empty Package in $udeb"
  [[ -n "$version" ]] || die "empty Version in $pkg"
  [[ -n "$arch" ]] || die "empty Architecture in $pkg"
  [[ "$section" == "debian-installer" ]] || die "$pkg: Section is '$section'"
  [[ "$menu" =~ ^[0-9]+$ ]] || die "$pkg: invalid Installer-Menu-Item '$menu'"
  [[ -n "$depends" ]] || warn "$pkg: empty Depends"

  ctl=$(mktemp -d)
  tmp_dirs+=("$ctl")
  dpkg-deb -e "$udeb" "$ctl"
  [[ -f "$ctl/templates" ]] || die "$pkg: no templates in control archive"
  grep -q "^Template: debian-installer/$pkg/title$" "$ctl/templates" ||
    die "$pkg: missing debian-installer/$pkg/title template"
  grep -q '^Description: ' "$ctl/templates" ||
    die "$pkg: templates have no Description fields"
  if grep -q '^_Description: ' "$ctl/templates"; then
    die "$pkg: templates still contain _Description (run po2debconf)"
  fi
  [[ -x "$ctl/postinst" ]] || die "$pkg: postinst is not executable"
  [[ -x "$ctl/isinstallable" ]] || die "$pkg: isinstallable is not executable"
  rm -rf "$ctl"

  if dpkg-deb -c "$udeb" |
    grep -q ' \./usr/lib/finish-install\.d/.*[^/]$'; then
    if dpkg-deb -c "$udeb" |
      grep ' \./usr/lib/finish-install\.d/.*[^/]$' |
      grep -qv '^-rwx'; then
      die "$pkg: finish-install hooks must be executable"
    fi
  fi
done

info "checking shell syntax"
while IFS= read -r -d '' file; do
  case "$file" in
    "$ROOT"/*/scripts/*.sh|"$ROOT"/*/scripts/0*|"$ROOT"/*/debian/*.postinst|"$ROOT"/*/debian/*.isinstallable)
      sh -n "$file"
      ;;
  esac
done < <(find "$ROOT" -type f -not -path "$ROOT/.git/*" -print0)

bash -n "$ROOT/tools/add-udebs-to-iso.sh"

info "checking debconf frontend usage"
postinsts=("$ROOT"/*/debian/*.postinst)
for file in "${postinsts[@]}"; do
  if grep -q 'db_stop' "$file"; then
    die "${file#"$ROOT"/}: db_stop shuts down the shared d-i frontend; use exit 10 instead"
  fi
done

if command -v shellcheck >/dev/null; then
  info "running shellcheck"
  mapfile -t shell_files < <(
    find "$ROOT" -type f \
      \( -path "$ROOT/*/scripts/*.sh" \
         -o -path "$ROOT/*/scripts/0*" \
         -o -path "$ROOT/*/debian/*.postinst" \
         -o -path "$ROOT/*/debian/*.isinstallable" \) \
      -not -path "$ROOT/.git/*" | sort
  )
  shell_files+=("$ROOT/tools/add-udebs-to-iso.sh")
  shellcheck -x "${shell_files[@]}" || {
    if [[ "${STRICT_SHELLCHECK:-0}" == 1 ]]; then
      die "shellcheck failed"
    fi
    warn "shellcheck reported issues (STRICT_SHELLCHECK=0)"
  }
else
  warn "shellcheck not installed; skipped"
fi

if [[ -n "${TEST_ISO:-}" ]]; then
  command -v bsdtar >/dev/null || die "bsdtar is required for TEST_ISO"
  command -v xorriso >/dev/null || die "xorriso is required for TEST_ISO"

  info "checking ISO compatibility: $TEST_ISO"
  iso_args=(--input "$TEST_ISO" --check-only)
  for udeb in "${udevs[@]}"; do
    iso_args+=(--udeb "$udeb")
  done

  set +e
  "$ROOT/tools/add-udebs-to-iso.sh" "${iso_args[@]}"
  rc=$?
  set -e

  if [[ "${EXPECT_ISO_FAIL:-0}" == 1 ]]; then
    [[ "$rc" -ne 0 ]] || die "expected ISO check to fail, but it passed"
    info "ISO check failed as expected"
  else
    [[ "$rc" -eq 0 ]] || die "ISO check failed"
  fi
else
  warn "TEST_ISO is not set; skipping ISO compatibility check"
fi

info "static checks passed"
