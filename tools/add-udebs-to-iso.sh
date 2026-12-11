#!/usr/bin/env bash
# Add udeb packages to a Debian installer ISO and validate the result.
#
# This script intentionally has no TUI. It is a Bash CLI similar in spirit to
# debian-airgapped-installer, but operates on the debian-installer udeb index
# instead of the target system's .deb index.
set -euo pipefail
export LC_ALL=C

verbosity=1
keep_files=0
check_only=0
force=0
allow_unresolved=0
print_preseed=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  color_info=$'\033[0;33m'
  color_ok=$'\033[0;32m'
  color_reset=$'\033[0m'
else
  color_info=''
  color_ok=''
  color_reset=''
fi

info() {
  if (( verbosity >= 1 )); then
    printf '%s%s%s\n' "$color_info" "$*" "$color_reset"
  fi
}

ok() {
  if (( verbosity >= 1 )); then
    printf '%s%s%s\n' "$color_ok" "$*" "$color_reset"
  fi
}

warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

die() {
  printf 'Error: %s\n' "$*" >&2
  exit 2
}

usage() {
  cat <<'EOF'
Usage: add-udebs-to-iso.sh --input ISO --udebs "path1.udeb path2.udeb" [options]

Options:
  --input ISO           input Debian installer ISO (required)
  --output ISO          output ISO (default: <input>-udebs.iso)
  --udeb PATH           add one udeb (repeatable)
  --udebs "A B C"       add several udebs (space separated)
  --arch ARCH           target architecture (default: from Release)
  --check-only          validate ISO and udebs, do not modify anything
  --allow-unresolved    only warn about missing udeb dependencies
  --target-package PKG  require a target .deb in the ISO repository (repeatable)
  --target-packages "A B"
                        require several target .deb packages
  --no-target-check     skip target .deb validation
  --print-preseed       print an anna/choose_modules preseed snippet
  --keep-files          keep the working directory
  --working-dir DIR     parent for temporary files (default: mktemp)
  --force               overwrite an existing output ISO
  -q, --quiet           only warnings and errors
  -v, --verbose         stream external command output
      --debug           verbose plus shell tracing (set -x)
  -h, --help            show this help

The script checks that the ISO is a Debian installer image, that the target
architecture matches, that the udebs are valid, and that their Depends/
Pre-Depends are satisfied by the ISO's debian-installer index, the installer
initrd's dpkg status, or the udebs being added.

It also checks target .deb packages declared by the added udebs in their
Installer-Target-Packages control field against the ISO's normal
main/binary-<arch>/Packages index. Use --target-package to add more.

Installer-Requires-EFI and Installer-Target-Architectures can be used by a
udeb to declare that it needs an EFI boot image or only supports some target
architectures. These fields are written as XB-Installer-* in debian/control
and appear without the XB- prefix in the built udeb. All fields are read from
the udeb's control file, so the tool does not contain a hardcoded module
list.
EOF
}

cleanup() {
  local status=$?
  trap - EXIT INT TERM

  if [[ -n "${work_dir:-}" && "$work_dir" != "/" ]]; then
    if (( keep_files )); then
      warn "Working directory kept: $work_dir"
    else
      chmod -R u+w -- "$work_dir" 2>/dev/null || true
      rm -rf -- "$work_dir"
    fi
  fi

  exit "$status"
}

input_iso=
output_iso=
arch=
working_dir_base=
udeb_specs=()
target_pkgs=()
no_target_check=0

if [[ $# -eq 0 ]]; then
  usage >&2
  exit 2
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -q|--quiet)
      verbosity=0
      shift
      ;;
    -v|--verbose)
      verbosity=2
      shift
      ;;
    --debug)
      verbosity=3
      shift
      ;;
    --input)
      [[ $# -ge 2 ]] || die "--input requires a value"
      input_iso=$2
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || die "--output requires a value"
      output_iso=$2
      shift 2
      ;;
    --arch)
      [[ $# -ge 2 ]] || die "--arch requires a value"
      arch=$2
      shift 2
      ;;
    --udeb)
      [[ $# -ge 2 ]] || die "--udeb requires a value"
      udeb_specs+=("$2")
      shift 2
      ;;
    --udebs)
      [[ $# -ge 2 ]] || die "--udebs requires a value"
      read -ra more_udebs <<< "$2"
      udeb_specs+=("${more_udebs[@]}")
      shift 2
      ;;
    --check-only)
      check_only=1
      shift
      ;;
    --allow-unresolved)
      allow_unresolved=1
      shift
      ;;
    --target-package)
      [[ $# -ge 2 ]] || die "--target-package requires a value"
      target_pkgs+=("$2")
      shift 2
      ;;
    --target-packages)
      [[ $# -ge 2 ]] || die "--target-packages requires a value"
      read -ra more_targets <<< "$2"
      target_pkgs+=("${more_targets[@]}")
      shift 2
      ;;
    --no-target-check)
      no_target_check=1
      shift
      ;;
    --print-preseed)
      print_preseed=1
      shift
      ;;
    --keep-files)
      keep_files=1
      shift
      ;;
    --working-dir)
      [[ $# -ge 2 ]] || die "--working-dir requires a value"
      working_dir_base=$2
      shift 2
      ;;
    --force)
      force=1
      shift
      ;;
    *)
      usage >&2
      exit 2
      ;;
  esac
done

if (( verbosity >= 3 )); then
  PS4='+ ${BASH_SOURCE}:${LINENO}: '
  set -x
fi

[[ -n "$input_iso" ]] || die "--input is required"
[[ -f "$input_iso" && -r "$input_iso" ]] || die "cannot read input ISO: $input_iso"
(( ${#udeb_specs[@]} > 0 )) || die "at least one --udeb/--udebs value is required"

for udeb in "${udeb_specs[@]}"; do
  [[ -f "$udeb" && -r "$udeb" ]] || die "cannot read udeb: $udeb"
  [[ "$udeb" == *.udeb ]] || die "not a .udeb file: $udeb"
done

required_tools=(bsdtar dpkg-deb cpio gzip md5sum sha256sum stat awk sed grep sort xargs find
  realpath mktemp basename dirname cat dd)
if (( ! check_only )); then
  required_tools+=(xorriso apt-ftparchive)
fi
for tool in "${required_tools[@]}"; do
  command -v "$tool" >/dev/null || die "required tool not found: $tool"
done

input_iso=$(realpath -e -- "$input_iso")
if [[ -z "$output_iso" ]]; then
  output_iso="${input_iso%.iso}-udebs.iso"
fi
output_iso=$(realpath -m -- "$output_iso")
[[ "$output_iso" != "$input_iso" ]] || die "--output must differ from --input"
if [[ -e "$output_iso" && "$force" -ne 1 ]]; then
  die "output exists: $output_iso (use --force to overwrite)"
fi
[[ -d "$(dirname -- "$output_iso")" ]] || die "output directory does not exist: $(dirname -- "$output_iso")"

if [[ -n "$working_dir_base" ]]; then
  [[ -d "$working_dir_base" ]] || die "--working-dir is not a directory: $working_dir_base"
  working_dir=$(mktemp -d -- "$working_dir_base/add-udebs.XXXXXXXX")
else
  working_dir=$(mktemp -d)
fi
work_dir=$working_dir
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

iso_root="$work_dir/iso"
mkdir -p "$iso_root"

info "Extracting $input_iso"
bsdtar -C "$iso_root" -xf "$input_iso"
chmod -R u+w -- "$iso_root"

# --- ISO structure and release -------------------------------------------------
mapfile -d '' -t release_files < <(
  find "$iso_root/dists" -mindepth 2 -maxdepth 2 -type f -name Release -print0
)
(( ${#release_files[@]} == 1 )) ||
  die "expected exactly one dists/*/Release file, found ${#release_files[@]}"
release_file=${release_files[0]}
release=$(basename -- "$(dirname -- "$release_file")")
info "Debian release: $release"

if [[ -z "$arch" ]]; then
  arch=$(awk '/^Architectures:/ { print $2; exit }' "$release_file")
fi
[[ -n "$arch" ]] || die "cannot determine architecture (use --arch)"
info "Target architecture: $arch"

di_dir="$iso_root/dists/$release/main/debian-installer/binary-$arch"
[[ -d "$di_dir" ]] || die "no debian-installer index for $arch in $release"
[[ -f "$iso_root/boot/grub/efi.img" || -f "$iso_root/isolinux/isolinux.bin" ]] ||
  die "ISO does not contain a supported boot image"

# --- Extract the udeb Packages index ------------------------------------------
udeb_index="$work_dir/udeb-Packages"
found_index=
for candidate in "$di_dir"/Packages "$di_dir"/Packages.gz "$di_dir"/Packages.xz \
  "$di_dir"/Packages.zst "$di_dir"/Packages.bz2 "$di_dir"/Packages.lz4; do
  [[ -e "$candidate" ]] || continue
  decompressor=
  case "$candidate" in
    *.gz) decompressor=(gzip -dc) ;;
    *.xz) decompressor=(xz -dc) ;;
    *.zst) decompressor=(zstd -dc) ;;
    *.bz2) decompressor=(bzip2 -dc) ;;
    *.lz4) decompressor=(lz4 -dc) ;;
  esac
  if [[ -n "$decompressor" ]]; then
    "${decompressor[@]}" "$candidate" > "$udeb_index"
  else
    cat "$candidate" > "$udeb_index"
  fi
  found_index=$candidate
  break
done
[[ -n "$found_index" ]] || die "no Packages index in $di_dir"
info "Using udeb index: ${found_index#$iso_root/}"

# --- Extract dpkg status from the installer initrd -----------------------------
status_file="$work_dir/initrd-status"
: > "$status_file"
initrd=
for candidate in "$iso_root"/install.*/initrd.gz "$iso_root"/install.*/initrd.xz \
  "$iso_root"/install.*/initrd.zst; do
  [[ -e "$candidate" ]] || continue
  initrd=$candidate
  break
done
if [[ -z "$initrd" ]]; then
  initrd=$(find "$iso_root" -type f -name 'initrd.*' -print -quit || true)
fi

if [[ -n "$initrd" && -f "$initrd" ]]; then
  info "Reading installed udebs from ${initrd#$iso_root/}"
  case "$initrd" in
    *.gz) gzip -dc "$initrd" | cpio -i --to-stdout var/lib/dpkg/status 2>/dev/null > "$status_file" || true ;;
    *.xz) xz -dc "$initrd" | cpio -i --to-stdout var/lib/dpkg/status 2>/dev/null > "$status_file" || true ;;
    *.zst) zstd -dc "$initrd" | cpio -i --to-stdout var/lib/dpkg/status 2>/dev/null > "$status_file" || true ;;
    *) cpio -i --to-stdout var/lib/dpkg/status < "$initrd" 2>/dev/null > "$status_file" || true ;;
  esac
  if [[ ! -s "$status_file" ]]; then
    warn "could not read dpkg status from the initrd; dependency checks use the ISO udeb index only"
  fi
else
  warn "installer initrd not found; dependency checks use the ISO udeb index only"
fi

# --- Collect package names and Provides ----------------------------------------
collect_names() {
  awk '
    BEGIN { RS = ""; FS = "\n" }
    {
      pkg = ""; provides = ""
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^Package: /)  pkg = substr($i, 10)
        if ($i ~ /^Provides: /) provides = substr($i, 11)
      }
      if (pkg != "") print pkg
      if (provides != "") {
        n = split(provides, a, ",")
        for (j = 1; j <= n; j++) {
          gsub(/^[ \t]+|[ \t]+$/, "", a[j])
          sub(/[ \t]*\(.*/, "", a[j])
          if (a[j] != "") print a[j]
        }
      }
    }
  ' "$1"
}

available="$work_dir/available-names"
: > "$available"
collect_names "$udeb_index" >> "$available"
collect_names "$status_file" >> "$available"

# Add names and Provides from the udebs being added before validating deps.
for udeb in "${udeb_specs[@]}"; do
  dpkg-deb -f "$udeb" > "$work_dir/control.$$"
  collect_names "$work_dir/control.$$" >> "$available"
done
sort -u "$available" -o "$available"

# --- Validate udebs -------------------------------------------------------------
for udeb in "${udeb_specs[@]}"; do
  pkg=$(dpkg-deb -f "$udeb" Package)
  version=$(dpkg-deb -f "$udeb" Version)
  package_arch=$(dpkg-deb -f "$udeb" Architecture)
  section=$(dpkg-deb -f "$udeb" Section 2>/dev/null || true)

  [[ -n "$pkg" ]] || die "udeb has no Package field: $udeb"
  [[ -n "$version" ]] || die "udeb has no Version field: $udeb"
  [[ "$section" == debian-installer ]] || warn "$pkg: Section is '$section', expected debian-installer"
  if [[ "$package_arch" != all && "$package_arch" != "$arch" ]]; then
    die "$pkg: architecture '$package_arch' does not match target '$arch'"
  fi
  info "Validated udeb: $pkg $version ($package_arch)"
done

for udeb in "${udeb_specs[@]}"; do
  pkg=$(dpkg-deb -f "$udeb" Package)

  requires_efi=$(dpkg-deb -f "$udeb" Installer-Requires-EFI 2>/dev/null || true)
  case "${requires_efi,,}" in
    ''|0|false|no)
      ;;
    1|true|yes)
      [[ -f "$iso_root/boot/grub/efi.img" ]] ||
        die "$pkg requires an ISO with an EFI boot image (boot/grub/efi.img)"
      ;;
    *)
      die "$pkg: invalid Installer-Requires-EFI value: $requires_efi"
      ;;
  esac

  target_arches=$(dpkg-deb -f "$udeb" Installer-Target-Architectures 2>/dev/null || true)
  if [[ -n "$target_arches" ]]; then
    read -ra allowed_arches <<< "${target_arches//,/ }"
    supported=0
    for allowed_arch in "${allowed_arches[@]}"; do
      [[ "$allowed_arch" == "$arch" ]] || continue
      supported=1
      break
    done
    (( supported == 1 )) ||
      die "$pkg supports only ${target_arches//,/ } (target architecture: $arch)"
  fi
done

# --- Dependency check -----------------------------------------------------------
missing_dep_clauses() {
  local deps=$1 available_file=$2 clause alt name found
  IFS=',' read -ra clauses <<< "$deps"
  for clause in "${clauses[@]}"; do
    clause=$(printf '%s' "$clause" | sed -e 's/\[[^]]*\]//g' -e 's/([^)]*)//g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [[ -n "$clause" ]] || continue
    IFS='|' read -ra alternatives <<< "$clause"
    found=0
    for alt in "${alternatives[@]}"; do
      name=$(printf '%s' "$alt" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
      [[ -n "$name" ]] || continue
      if grep -Fxq "$name" "$available_file"; then
        found=1
        break
      fi
    done
    if (( found == 0 )); then
      printf '%s\n' "$clause"
    fi
  done
}

missing=()
check_deps() {
  local udeb=$1 pkg=$2 field value clause
  for field in Depends Pre-Depends; do
    value=$(dpkg-deb -f "$udeb" "$field" 2>/dev/null || true)
    [[ -n "$value" ]] || continue
    while IFS= read -r clause; do
      [[ -n "$clause" ]] || continue
      missing+=("$pkg: $clause")
    done < <(missing_dep_clauses "$value" "$available")
  done
}

for udeb in "${udeb_specs[@]}"; do
  pkg=$(dpkg-deb -f "$udeb" Package)
  check_deps "$udeb" "$pkg"
done

if (( ${#missing[@]} > 0 )); then
  printf 'Unresolved udeb dependencies:\n' >&2
  printf '  %s\n' "${missing[@]}" >&2
  if (( allow_unresolved )); then
    warn "continuing despite unresolved udeb dependencies (--allow-unresolved)"
  else
    die "add the missing udebs with --udeb/--udebs or use --allow-unresolved"
  fi
else
  ok "All udeb dependencies are satisfied by the ISO index, initrd status, or added udebs."
fi

# --- Target .deb dependency check ----------------------------------------------
if (( no_target_check == 0 )); then
  # Target packages are declared by each udeb, so adding a new module does not
  # require changing this script. Explicit --target-package values are added
  # on top of the declarations.
  for udeb in "${udeb_specs[@]}"; do
    declared_targets=$(dpkg-deb -f "$udeb" Installer-Target-Packages 2>/dev/null || true)
    [[ -n "$declared_targets" ]] || continue
    read -ra declared_pkgs <<< "${declared_targets//,/ }"
    target_pkgs+=("${declared_pkgs[@]}")
  done

  # Deduplicate while preserving order.
  if (( ${#target_pkgs[@]} > 0 )); then
    mapfile -t target_pkgs < <(printf '%s\n' "${target_pkgs[@]}" | awk 'NF && !seen[$0]++')
  fi

  target_dir="$iso_root/dists/$release/main/binary-$arch"
  target_index="$work_dir/target-Packages"
  target_index_file=
  for candidate in "$target_dir"/Packages "$target_dir"/Packages.gz "$target_dir"/Packages.xz \
    "$target_dir"/Packages.zst "$target_dir"/Packages.bz2 "$target_dir"/Packages.lz4; do
    [[ -e "$candidate" ]] || continue
    case "$candidate" in
      *.gz) gzip -dc "$candidate" > "$target_index" ;;
      *.xz) xz -dc "$candidate" > "$target_index" ;;
      *.zst) zstd -dc "$candidate" > "$target_index" ;;
      *.bz2) bzip2 -dc "$candidate" > "$target_index" ;;
      *.lz4) lz4 -dc "$candidate" > "$target_index" ;;
      *) cat "$candidate" > "$target_index" ;;
    esac
    target_index_file=$candidate
    break
  done

  if [[ -z "$target_index_file" ]]; then
    if (( ${#target_pkgs[@]} > 0 )); then
      warn "no target Packages index in $target_dir; cannot check: ${target_pkgs[*]}"
    fi
  else
    target_available="$work_dir/target-available-names"
    collect_names "$target_index" | sort -u > "$target_available"

    target_missing=()
    for pkg in "${target_pkgs[@]}"; do
      stanza=$(awk -v pkg="$pkg" '
        BEGIN { RS = "" }
        {
          split($0, lines, "\n")
          if (lines[1] == "Package: " pkg) { print; exit }
        }
      ' "$target_index")
      if [[ -z "$stanza" ]]; then
        target_missing+=("$pkg (package not found)")
        continue
      fi
      for field in Depends Pre-Depends; do
        value=$(printf '%s\n' "$stanza" | awk -v field="$field" '
          index($0, field ": ") == 1 { print substr($0, length(field) + 3); exit }
        ')
        [[ -n "$value" ]] || continue
        while IFS= read -r clause; do
          [[ -n "$clause" ]] || continue
          target_missing+=("$pkg: $clause")
        done < <(missing_dep_clauses "$value" "$target_available")
      done
    done

    if (( ${#target_missing[@]} > 0 )); then
      printf 'Unresolved target .deb dependencies in the ISO repository:\n' >&2
      printf '  %s\n' "${target_missing[@]}" >&2
      if (( allow_unresolved )); then
        warn "continuing despite missing target packages (--allow-unresolved)"
      else
        die "add them with debian-airgapped-installer --packages \"...\" or --target-package, or use --allow-unresolved"
      fi
    else
      ok "Target packages are available in the ISO repository: ${target_pkgs[*]:-(none required)}"
    fi
  fi
fi

if (( check_only )); then
  ok "ISO and udebs look compatible; no files were modified."
  exit 0
fi

# --- Install udebs into the ISO tree -------------------------------------------
custom_pool="$iso_root/pool/main/custom"
mkdir -p "$custom_pool"
index_work="$work_dir/Packages.new"
cp "$udeb_index" "$index_work"

for udeb in "${udeb_specs[@]}"; do
  pkg=$(dpkg-deb -f "$udeb" Package)
  basename_udeb=$(basename -- "$udeb")
  info "Adding $pkg"
  cp -- "$udeb" "$custom_pool/$basename_udeb"

  # Remove an existing stanza for the same package.
  awk -v pkg="$pkg" '
    BEGIN { RS = ""; ORS = "\n\n" }
    {
      split($0, lines, "\n")
      if (lines[1] != "Package: " pkg) print
    }
  ' "$index_work" > "$index_work.tmp"
  mv "$index_work.tmp" "$index_work"

  {
    dpkg-deb -f "$udeb"
    printf 'Filename: pool/main/custom/%s\n' "$basename_udeb"
    printf 'Size: %s\n' "$(stat -c %s -- "$udeb")"
    printf 'MD5sum: %s\n' "$(md5sum -- "$udeb" | awk '{ print $1 }')"
    printf 'SHA256: %s\n' "$(sha256sum -- "$udeb" | awk '{ print $1 }')"
    printf '\n'
  } >> "$index_work"
done

mv "$index_work" "$di_dir/Packages"

# Keep all compressed variants that existed in the input ISO in sync.
for variant in "$di_dir"/Packages.*; do
  [[ -e "$variant" ]] || continue
  case "${variant##*.}" in
    gz) gzip -9n -c "$di_dir/Packages" > "$variant" ;;
    xz) xz -9e -c "$di_dir/Packages" > "$variant" ;;
    bz2) bzip2 -9 -c "$di_dir/Packages" > "$variant" ;;
    zst) zstd -19 -c "$di_dir/Packages" > "$variant" ;;
    lz4)
      if command -v lz4 >/dev/null; then
        lz4 -9 -c "$di_dir/Packages" > "$variant"
      else
        rm -f -- "$variant"
      fi
      ;;
    lzma) lzma -9 -c "$di_dir/Packages" > "$variant" ;;
    *) rm -f -- "$variant" ;;
  esac
done
[[ -f "$di_dir/Packages.gz" ]] || gzip -9n -c "$di_dir/Packages" > "$di_dir/Packages.gz"

# --- Update Release checksums and ISO md5sum -----------------------------------
info "Updating Release checksums"
if grep -q '^MD5Sum:' "$release_file"; then
  sed -i '/^MD5Sum:/,$d' "$release_file"
  apt-ftparchive release "$(dirname -- "$release_file")" >> "$release_file"
else
  apt-ftparchive release "$(dirname -- "$release_file")" > "$release_file"
fi
for sig in Release.gpg InRelease; do
  if [[ -e "$(dirname -- "$release_file")/$sig" ]]; then
    rm -f -- "$(dirname -- "$release_file")/$sig"
    warn "removed stale $sig; modified ISO is unsigned"
  fi
done

info "Updating md5sum.txt"
(
  cd "$iso_root"
  find . -type f ! -name 'md5sum.txt' ! -path './isolinux/*' -print0 |
    sort -z | xargs -0 md5sum
) > "$iso_root/md5sum.txt"

# --- Repack ---------------------------------------------------------------------
boot_opts=()
if [[ -f "$iso_root/isolinux/isolinux.bin" ]]; then
  mbr_template="$work_dir/isohdpfx.bin"
  dd if="$input_iso" bs=432 count=1 of="$mbr_template" status=none
  boot_opts+=(
    -isohybrid-mbr "$mbr_template"
    -b isolinux/isolinux.bin
    -c isolinux/boot.cat
    -boot-load-size 4 -boot-info-table -no-emul-boot
  )
fi
if [[ -f "$iso_root/boot/grub/efi.img" ]]; then
  (( ${#boot_opts[@]} == 0 )) || boot_opts+=(-eltorito-alt-boot)
  boot_opts+=(-e boot/grub/efi.img -no-emul-boot -isohybrid-gpt-basdat)
  [[ "$arch" != amd64 ]] || boot_opts+=(-isohybrid-apm-hfsplus)
fi
(( ${#boot_opts[@]} > 0 )) || die "no supported boot images found in ISO"

iso_label=$(xorriso -indev "$input_iso" 2>&1 |
  awk -F"'" '/Volume id/ { print $2; exit }')
[[ -n "$iso_label" ]] || die "cannot read ISO volume label"

info "Creating $output_iso"
xorriso -as mkisofs \
  -r -V "$iso_label" \
  -o "$output_iso" \
  -J -joliet-long -cache-inodes \
  "${boot_opts[@]}" \
  "$iso_root"

ok "Modified ISO created: $output_iso"

if (( print_preseed )); then
  printf '\n# Add to preseed.cfg to load the udebs automatically:\n'
  printf 'd-i anna/choose_modules string'
  for udeb in "${udeb_specs[@]}"; do
    printf ' %s' "$(dpkg-deb -f "$udeb" Package)"
  done
  printf '\n'
fi
