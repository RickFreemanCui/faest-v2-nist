#!/usr/bin/env bash
set -u
set -o pipefail

usage() {
  cat <<'EOF'
Usage: ./benchmark_reference.sh [options]

Options:
  --openssl              Build with OpenSSL AES backend (default).
  --no-openssl           Build without OpenSSL; use bundled portable AES code.
  -n, --reps COUNT       Repetition count for keygen/sign/verify (default: 100).
  -o, --output FILE      CSV output path (default: bench_output_$(date -Idate).csv).
  --schemes LIST         Optional comma-separated parameter sets to run.
  -h, --help             Show this help.

Environment:
  CC                     C compiler (default: cc).
  CFLAGS                 Extra/default C flags. If unset, uses the reference Makefile defaults.
  CPPFLAGS               Extra preprocessor flags.
  LDFLAGS                Extra linker flags, e.g. OpenSSL library path.
  LDLIBS                 Extra libraries.
  OPENSSL_CFLAGS         OpenSSL include flags; auto-detected with pkg-config if unset.
  OPENSSL_LIBS           OpenSSL linker flags; auto-detected with pkg-config if unset.
EOF
}

date_idate() {
  date -Idate 2>/dev/null || date +%F
}

csv_escape() {
  local value=${1-}
  value=${value//\"/\"\"}
  printf '"%s"' "$value"
}

append_row() {
  local output=$1
  local git_commit=$2
  local paramset=$3
  local openssl_enabled=$4
  local reps=$5
  local message_len=$6
  local compiler=$7
  local cflags=$8
  local cppflags=$9
  local ldflags=${10}
  local ldlibs=${11}
  local status=${12}
  local metrics=${13}

  {
    csv_escape "$git_commit"; printf ','
    csv_escape "$paramset"; printf ','
    csv_escape "$openssl_enabled"; printf ','
    printf '%s,%s,' "$reps" "$message_len"
    csv_escape "$compiler"; printf ','
    csv_escape "$cflags"; printf ','
    csv_escape "$cppflags"; printf ','
    csv_escape "$ldflags"; printf ','
    csv_escape "$ldlibs"; printf ','
    csv_escape "$status"
    if [[ -n "$metrics" ]]; then
      printf ',%s\n' "$metrics"
    else
      printf ',,,,,,,,,,,,,\n'
    fi
  } >> "$output"
}

openssl_enabled=1
reps=100
output="bench_output_$(date_idate).csv"
message_len=32
schemes_filter=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --openssl)
      openssl_enabled=1
      shift
      ;;
    --no-openssl)
      openssl_enabled=0
      shift
      ;;
    -n|--reps|--count)
      if [[ $# -lt 2 ]]; then
        echo "missing value for $1" >&2
        exit 2
      fi
      reps=$2
      shift 2
      ;;
    -o|--output)
      if [[ $# -lt 2 ]]; then
        echo "missing value for $1" >&2
        exit 2
      fi
      output=$2
      shift 2
      ;;
    --schemes)
      if [[ $# -lt 2 ]]; then
        echo "missing value for $1" >&2
        exit 2
      fi
      schemes_filter=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if ! [[ "$reps" =~ ^[0-9]+$ ]] || [[ "$reps" -eq 0 ]]; then
  echo "repetition count must be a positive integer" >&2
  exit 2
fi

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel 2>/dev/null || printf '%s\n' "$script_dir/..")
git_commit=$(git -C "$repo_root" rev-parse --short HEAD 2>/dev/null || printf 'unknown')
cc=${CC:-cc}
base_cflags=${CFLAGS:-"-g -O3 -std=gnu11 -march=native -Wno-psabi"}
extra_cppflags=${CPPFLAGS:-}
extra_ldflags=${LDFLAGS:-}
extra_ldlibs=${LDLIBS:-}
openssl_cflags=${OPENSSL_CFLAGS:-}
openssl_libs=${OPENSSL_LIBS:-}
if [[ "$openssl_enabled" -eq 1 && ( -z "$openssl_cflags" || -z "$openssl_libs" ) ]] &&
  command -v pkg-config >/dev/null 2>&1 && pkg-config --exists openssl; then
  [[ -n "$openssl_cflags" ]] || openssl_cflags=$(pkg-config --cflags openssl)
  [[ -n "$openssl_libs" ]] || openssl_libs=$(pkg-config --libs openssl)
fi
if [[ "$openssl_enabled" -eq 1 && -z "$openssl_libs" ]]; then
  openssl_libs="-lcrypto"
fi
build_root="$script_dir/.bench-build"
mkdir -p "$build_root" "$(dirname "$output")"

header='git_commit,paramset,openssl_enabled,repetitions,message_len,compiler,cflags,cppflags,ldflags,ldlibs,status,public_key_bytes,secret_key_bytes,signature_bytes,keygen_total_sec,keygen_avg_ms,keygen_ops_per_sec,sign_total_sec,sign_avg_ms,sign_ops_per_sec,verify_total_sec,verify_avg_ms,verify_ops_per_sec,checksum'
if [[ ! -f "$output" ]]; then
  printf '%s\n' "$header" > "$output"
fi

for scheme_dir in "$script_dir"/faest*; do
  [[ -d "$scheme_dir" ]] || continue
  paramset=$(basename "$scheme_dir")
  if [[ -n "$schemes_filter" ]]; then
    selected=0
    IFS=',' read -r -a requested_schemes <<< "$schemes_filter"
    for requested_scheme in "${requested_schemes[@]}"; do
      if [[ "$paramset" == "$requested_scheme" ]]; then
        selected=1
        break
      fi
    done
    [[ "$selected" -eq 1 ]] || continue
  fi
  build_dir="$build_root/$paramset"
  binary="$build_dir/bench_api"
  log_file="$build_dir/build.log"
  mkdir -p "$build_dir"

  cppflags="$extra_cppflags -I$scheme_dir -I$scheme_dir/sha3 -DNDEBUG -DFAEST_EXPORT="
  ldflags="$extra_ldflags"
  ldlibs="$extra_ldlibs"
  if [[ "$openssl_enabled" -eq 1 ]]; then
    cppflags="$cppflags -DHAVE_OPENSSL $openssl_cflags"
    ldlibs="$ldlibs $openssl_libs"
  fi

  sources=("$scheme_dir"/*.c "$scheme_dir"/sha3/*.c "$script_dir/bench_api.c")
  echo "building $paramset (openssl=$openssl_enabled)" >&2
  if ! "$cc" $cppflags $base_cflags "${sources[@]}" $ldflags $ldlibs -o "$binary" >"$log_file" 2>&1; then
    echo "build failed for $paramset; see $log_file" >&2
    append_row "$output" "$git_commit" "$paramset" "$openssl_enabled" "$reps" "$message_len" \
      "$cc" "$base_cflags" "$cppflags" "$ldflags" "$ldlibs" "build_failed" ""
    continue
  fi

  echo "running $paramset (reps=$reps)" >&2
  metrics=$("$binary" "$reps" "$message_len" 2>"$build_dir/run.log")
  run_status=$?
  if [[ "$run_status" -ne 0 ]]; then
    echo "run failed for $paramset; see $build_dir/run.log" >&2
    append_row "$output" "$git_commit" "$paramset" "$openssl_enabled" "$reps" "$message_len" \
      "$cc" "$base_cflags" "$cppflags" "$ldflags" "$ldlibs" "run_failed" ""
    continue
  fi

  append_row "$output" "$git_commit" "$paramset" "$openssl_enabled" "$reps" "$message_len" \
    "$cc" "$base_cflags" "$cppflags" "$ldflags" "$ldlibs" "ok" "$metrics"
done

echo "wrote $output" >&2
