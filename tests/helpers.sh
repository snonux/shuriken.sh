#!/usr/bin/env bash
set -euo pipefail

: "${TEST_REPO_ROOT:=${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}}"
: "${TEST_SHURIKEN:=${SHURIKEN:-$TEST_REPO_ROOT/bin/shuriken}}"
: "${TEST_IMAGEMAGICK:=magick}"
: "${TEST_TMPDIR:=}"

test::setup() {
    TEST_TMPDIR=$(mktemp -d)
}

test::teardown() {
    if [ -n "$TEST_TMPDIR" ]; then
        rm -rf "$TEST_TMPDIR"
        TEST_TMPDIR=''
    fi
}

test::run_case() {
    local -r description="$1"; shift
    local output_file
    local -i status=0

    output_file=$(mktemp)
    set +e
    ( set -euo pipefail; trap test::teardown EXIT; "$@" ) \
        > "$output_file" 2>&1
    status=$?
    set -e

    if (( status != 0 )); then
        echo "FAIL: $description" >&2
        cat "$output_file" >&2
        rm -f "$output_file"
        exit 1
    fi

    rm -f "$output_file"
}

# Runs a shuriken action body in an isolated subshell and returns its status.
#
# Production runs action bodies in-process (see run_configured_action_body in
# src/lib/action.source.sh). A few action bodies (notably generate_staged) flip
# errexit back on internally and "return" a non-zero status while errexit is
# active, which aborts the *caller's* shell on failure. In production that is
# correct: main runs under "set -euo pipefail" and a generation failure should
# end the process. A handful of tests, however, need to capture that failure
# status and keep asserting afterwards. They used to get isolation for free from
# the old serialized-subprocess runner; now that production runs in-process, this
# test-only shim provides the minimal "run it where an abort can't kill me"
# wrapper. The subshell catches any errexit/trap-driven abort, so the caller can
# read the status with "$?".
test::run_action_isolated() {
    ( "$@" )
}

test::assert_failure() {
    local -r description="$1"; shift
    local output_file
    local -i status=0

    output_file=$(mktemp)
    set +e
    "$@" > "$output_file" 2>&1
    status=$?
    set -e

    if (( status == 0 )); then
        echo "FAIL: $description" >&2
        cat "$output_file" >&2
        rm -f "$output_file"
        exit 1
    fi

    rm -f "$output_file"
}

test::capture_failure_output() {
    local output
    local output_file
    local -i status=0

    output_file=$(mktemp)
    set +e
    "$@" > "$output_file" 2>&1
    status=$?
    set -e

    if (( status == 0 )); then
        echo 'FAIL: expected command to fail' >&2
        output=$(<"$output_file")
        echo "$output" >&2
        rm -f "$output_file"
        exit 1
    fi

    output=$(<"$output_file")
    rm -f "$output_file"
    printf '%s\n' "$output"
}

test::assert_contains() {
    local -r needle="$1"; shift
    local -r haystack="$1"; shift

    if [[ "$haystack" != *"$needle"* ]]; then
        echo "FAIL: expected output to contain $needle" >&2
        echo "$haystack" >&2
        exit 1
    fi
}

test::assert_not_contains() {
    local -r needle="$1"; shift
    local -r haystack="$1"; shift

    if [[ "$haystack" == *"$needle"* ]]; then
        echo "FAIL: expected output not to contain $needle" >&2
        echo "$haystack" >&2
        exit 1
    fi
}

test::assert_contains_before() {
    local -r first="$1"; shift
    local -r second="$1"; shift
    local -r haystack="$1"; shift
    local before_first

    before_first="${haystack%%"$first"*}"

    if [[ "$haystack" != *"$first"* \
        || "$haystack" != *"$second"* \
        || "$before_first" == *"$second"* ]]; then
        echo "FAIL: expected $first to appear before $second" >&2
        echo "$haystack" >&2
        exit 1
    fi
}

test::assert_file_exists() {
    local -r path="$1"; shift

    if [ ! -f "$path" ]; then
        echo "FAIL: expected file $path to exist" >&2
        exit 1
    fi
}

test::assert_dir_exists() {
    local -r path="$1"; shift

    if [ ! -d "$path" ]; then
        echo "FAIL: expected directory $path to exist" >&2
        exit 1
    fi
}

test::assert_path_absent() {
    local -r path="$1"; shift

    if [ -e "$path" ]; then
        echo "FAIL: expected $path to be absent" >&2
        exit 1
    fi
}

test::assert_find_count() {
    local -r expected="$1"; shift
    local -r dir="$1"; shift
    local -r name="$1"; shift
    local actual

    actual=$(find "$dir" -maxdepth 1 -type f -name "$name" | wc -l)

    if [ "$actual" -ne "$expected" ]; then
        echo "FAIL: expected $expected files matching $name in $dir" >&2
        echo "found $actual" >&2
        exit 1
    fi
}

test::assert_no_staging_dirs() {
    local -r dir="$1"; shift
    local found

    found=$(find "$dir" -type d -name '.shuriken.*' -print -quit)

    if [ -n "$found" ]; then
        echo "FAIL: expected no staging directories under $dir" >&2
        echo "found $found" >&2
        exit 1
    fi
}

test::run_shuriken() {
    "$TEST_SHURIKEN" "$@" 2>&1
}

test::install_fake_imagemagick() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"
    TEST_IMAGEMAGICK="$bin_dir/magick"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = identify ]; then
    if [ -n "${TEST_IMAGEMAGICK_IDENTIFY_LOG:-}" ]; then
        printf '%s\n' "$*" >> "$TEST_IMAGEMAGICK_IDENTIFY_LOG"
    fi
    # Simulate a corrupt photo / identify failure when the fixture matches the
    # configured failing target (or "*" for any photo). Emit an error to stderr
    # and exit non-zero so callers can exercise the failure path.
    if [ -n "${TEST_IMAGEMAGICK_IDENTIFY_FAIL:-}" ]; then
        target="${@: -1}"
        if [ "$TEST_IMAGEMAGICK_IDENTIFY_FAIL" = '*' ] \
            || [[ "$target" == *"$TEST_IMAGEMAGICK_IDENTIFY_FAIL"* ]]; then
            printf 'identify: corrupt image\n' >&2
            exit 1
        fi
    fi
    if [ -n "${TEST_IMAGEMAGICK_IDENTIFY_OUTPUT:-}" ]; then
        printf '%s\n' "$TEST_IMAGEMAGICK_IDENTIFY_OUTPUT"
    fi
    exit 0
fi

dest="${@: -1}"
mkdir -p "$(dirname "$dest")"
{
    printf 'fake image\n'
    printf 'args:'
    printf ' %q' "$@"
    printf '\n'
} > "$dest"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_parallel_imagemagick_spy() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = identify ]; then
    exit 0
fi

lock_file="${TEST_PARALLEL_MAGICK_LOCK:?}"
active_file="${TEST_PARALLEL_MAGICK_ACTIVE:?}"
max_file="${TEST_PARALLEL_MAGICK_MAX:?}"
log_file="${TEST_PARALLEL_MAGICK_LOG:?}"

(
    flock 9
    active=0
    if [ -f "$active_file" ]; then
        active=$(<"$active_file")
    fi
    active=$(( active + 1 ))
    printf '%s\n' "$active" > "$active_file"

    max=0
    if [ -f "$max_file" ]; then
        max=$(<"$max_file")
    fi
    if (( active > max )); then
        printf '%s\n' "$active" > "$max_file"
    fi

    printf 'start %s %s\n' "$active" "$*" >> "$log_file"
) 9>"$lock_file"

sleep 0.1

dest="${@: -1}"
mkdir -p "$(dirname "$dest")"
{
    printf 'fake image\n'
    printf 'args:'
    printf ' %q' "$@"
    printf '\n'
} > "$dest"

(
    flock 9
    active=$(<"$active_file")
    active=$(( active - 1 ))
    printf '%s\n' "$active" > "$active_file"
    printf 'finish %s %s\n' "$active" "$*" >> "$log_file"
) 9>"$lock_file"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_wait_n_imagemagick_spy() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = identify ]; then
    exit 0
fi

lock_file="${TEST_WAIT_N_MAGICK_LOCK:?}"
log_file="${TEST_WAIT_N_MAGICK_LOG:?}"
dest="${@: -1}"
dest_name="$(basename "$dest")"
dest_dir="$(basename "$(dirname "$dest")")"
dest_label="$dest_dir/$dest_name"

(
    flock 9
    printf 'start %s\n' "$dest_label" >> "$log_file"
) 9>"$lock_file"

if [ "$dest_label" = 'photos/01.jpg' ]; then
    sleep "${TEST_WAIT_N_SLOW_SECONDS:-0.4}"
else
    sleep "${TEST_WAIT_N_FAST_SECONDS:-0.02}"
fi

mkdir -p "$(dirname "$dest")"
{
    printf 'fake image\n'
    printf 'args:'
    printf ' %q' "$@"
    printf '\n'
} > "$dest"

(
    flock 9
    printf 'finish %s\n' "$dest_label" >> "$log_file"
) 9>"$lock_file"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_parallel_identify_spy() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = identify ]; then
    lock_file="${TEST_PARALLEL_IDENTIFY_LOCK:?}"
    active_file="${TEST_PARALLEL_IDENTIFY_ACTIVE:?}"
    max_file="${TEST_PARALLEL_IDENTIFY_MAX:?}"
    log_file="${TEST_PARALLEL_IDENTIFY_LOG:?}"

    (
        flock 9
        active=0
        if [ -f "$active_file" ]; then
            active=$(<"$active_file")
        fi
        active=$(( active + 1 ))
        printf '%s\n' "$active" > "$active_file"

        max=0
        if [ -f "$max_file" ]; then
            max=$(<"$max_file")
        fi
        if (( active > max )); then
            printf '%s\n' "$active" > "$max_file"
        fi

        printf 'start %s %s\n' "$active" "$*" >> "$log_file"
    ) 9>"$lock_file"

    sleep 0.1
    printf '  exif:Make: ParallelCam\n'

    (
        flock 9
        active=$(<"$active_file")
        active=$(( active - 1 ))
        printf '%s\n' "$active" > "$active_file"
        printf 'finish %s %s\n' "$active" "$*" >> "$log_file"
    ) 9>"$lock_file"
    exit 0
fi

dest="${@: -1}"
mkdir -p "$(dirname "$dest")"
{
    printf 'fake image\n'
    printf 'args:'
    printf ' %q' "$@"
    printf '\n'
} > "$dest"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::write_parallel_template_spy_file() {
    local -r template_path="$1"; shift
    local -r template_label="$1"; shift
    local -r lock_file="$1"; shift
    local -r active_file="$1"; shift
    local -r max_file="$1"; shift
    local -r log_file="$1"; shift

    {
        printf 'template_label=%q\n' "$template_label"
        printf 'lock_file=%q\n' "$lock_file"
        printf 'active_file=%q\n' "$active_file"
        printf 'max_file=%q\n' "$max_file"
        printf 'log_file=%q\n' "$log_file"
        cat <<'TEMPLATE'

(
    flock 9
    active=0
    if [ -f "$active_file" ]; then
        active=$(<"$active_file")
    fi
    active=$(( active + 1 ))
    printf '%s\n' "$active" > "$active_file"

    max=0
    if [ -f "$max_file" ]; then
        max=$(<"$max_file")
    fi
    if (( active > max )); then
        printf '%s\n' "$active" > "$max_file"
    fi

    printf 'start %s %s %s\n' \
        "$active" "$template_label" "$render_photo_html" >> "$log_file"
) 9>"$lock_file"

sleep "${TEST_TEMPLATE_SPY_SLEEP_SECONDS:-0.1}"
printf '<div class="%s">%s</div>\n' "$template_label" "$render_photo_html"

(
    flock 9
    active=$(<"$active_file")
    active=$(( active - 1 ))
    printf '%s\n' "$active" > "$active_file"
    printf 'finish %s %s %s\n' \
        "$active" "$template_label" "$render_photo_html" >> "$log_file"
) 9>"$lock_file"
TEMPLATE
    } > "$template_path"
}

test::install_parallel_template_spy() {
    local -r template_dir="$1"; shift
    local -r lock_file="$1"; shift
    local -r active_file="$1"; shift
    local -r max_file="$1"; shift
    local -r log_file="$1"; shift

    mkdir -p "$template_dir"
    cp "$TEST_REPO_ROOT"/share/templates/default/*.tmpl "$template_dir/"
    test::write_parallel_template_spy_file \
        "$template_dir/view.tmpl" \
        view \
        "$lock_file" \
        "$active_file" \
        "$max_file" \
        "$log_file"
    test::write_parallel_template_spy_file \
        "$template_dir/details.tmpl" \
        details \
        "$lock_file" \
        "$active_file" \
        "$max_file" \
        "$log_file"
}

test::install_failing_imagemagick() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

echo 'simulated ImageMagick failure' >&2
exit 42
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_hanging_imagemagick() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

sleep "${TEST_HANG_SECONDS:-5}"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_blocking_imagemagick() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/magick" <<'MAGICK'
#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = identify ]; then
    exit 0
fi

if [ -n "${TEST_BLOCKING_MAGICK_TERMINATED:-}" ]; then
    trap 'printf "terminated\n" > "$TEST_BLOCKING_MAGICK_TERMINATED"; exit 143' \
        INT TERM HUP
fi

printf 'started\n' > "${TEST_BLOCKING_MAGICK_STARTED:?}"
while [ ! -e "${TEST_BLOCKING_MAGICK_RELEASE:?}" ]; do
    sleep 0.1
done
exit "${TEST_BLOCKING_MAGICK_EXIT:-42}"
MAGICK
    chmod 0755 "$bin_dir/magick"
    cp "$bin_dir/magick" "$bin_dir/convert"
}

test::install_failing_generation_tools() {
    local -r bin_dir="$1"; shift
    local name

    mkdir -p "$bin_dir"

    for name in magick convert tar; do
        cat > "$bin_dir/$name" <<'TOOL'
#!/usr/bin/env bash
set -euo pipefail

if [ -n "${TEST_FORBIDDEN_TOOL_LOG:-}" ]; then
    printf 'called %s\n' "$(basename "$0")" >> "$TEST_FORBIDDEN_TOOL_LOG"
fi
echo "unexpected generation tool invocation: $(basename "$0")" >&2
exit 97
TOOL
        chmod 0755 "$bin_dir/$name"
    done
}

test::install_mv_spy() {
    local -r bin_dir="$1"; shift
    local real_mv

    mkdir -p "$bin_dir"
    real_mv=$(command -v mv)

    cat > "$bin_dir/mv" <<MV
#!/usr/bin/env bash
set -euo pipefail

count=0
if [ -n "\${TEST_MV_COUNT_FILE:-}" ] && [ -f "\$TEST_MV_COUNT_FILE" ]; then
    count=\$(<"\$TEST_MV_COUNT_FILE")
fi
count=\$(( count + 1 ))
if [ -n "\${TEST_MV_COUNT_FILE:-}" ]; then
    printf '%s\n' "\$count" > "\$TEST_MV_COUNT_FILE"
fi

if [[ -n "\${TEST_FAIL_MV_ON:-}" && "\$count" = "\$TEST_FAIL_MV_ON" ]]; then
    echo 'simulated mv failure' >&2
    exit 42
fi

"$real_mv" "\$@"
MV
    chmod 0755 "$bin_dir/mv"
}

test::install_sort_spy() {
    local -r bin_dir="$1"; shift
    local real_sort

    mkdir -p "$bin_dir"
    real_sort=$(command -v sort)

    cat > "$bin_dir/sort" <<SORT
#!/usr/bin/env bash
set -euo pipefail

input_file=\$(mktemp)
cat > "\$input_file"

if [[ -n "\${TEST_SORT_LOG:-}" && " \$* " == *" -R "* ]] \\
    && grep -q '[.]jpg$' "\$input_file"; then
    printf 'photo-shuffle %s\n' "\$*" >> "\$TEST_SORT_LOG"
    tac "\$input_file"
    rm -f "\$input_file"
    exit 0
fi

"$real_sort" "\$@" "\$input_file"
rm -f "\$input_file"
SORT
    chmod 0755 "$bin_dir/sort"
}

test::install_tar_spy() {
    local -r bin_dir="$1"; shift
    local real_tar

    mkdir -p "$bin_dir"
    real_tar=$(command -v tar)

    cat > "$bin_dir/tar" <<TAR
#!/usr/bin/env bash
set -euo pipefail

{
    printf 'argc=%s\n' "\$#"
    i=0
    for arg in "\$@"; do
        printf 'arg%s=%q\n' "\$i" "\$arg"
        i=\$(( i + 1 ))
    done
} >> "\$TEST_TAR_LOG"

"$real_tar" "\$@"
TAR
    chmod 0755 "$bin_dir/tar"
}

test::install_rsync_spy() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/rsync" <<'RSYNC'
#!/usr/bin/env bash
set -euo pipefail

{
    printf 'argc=%s\n' "$#"
    i=0
    for arg in "$@"; do
        printf 'arg%s=%q\n' "$i" "$arg"
        i=$(( i + 1 ))
    done
} >> "$TEST_RSYNC_LOG"
RSYNC
    chmod 0755 "$bin_dir/rsync"
}

# An rsync spy that logs every invocation (like install_rsync_spy) but exits
# non-zero when the destination (last argument) equals TEST_RSYNC_FAIL_DEST.
# Used to prove sync_dist isolates a failing destination: it must still attempt
# the remaining mirrors and report overall failure.
test::install_rsync_spy_failing_one() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/rsync" <<'RSYNC'
#!/usr/bin/env bash
set -euo pipefail

{
    printf 'argc=%s\n' "$#"
    i=0
    for arg in "$@"; do
        printf 'arg%s=%q\n' "$i" "$arg"
        i=$(( i + 1 ))
    done
} >> "$TEST_RSYNC_LOG"

# The destination is the final positional argument.
dest="${@: -1}"
if [[ "$dest" == "${TEST_RSYNC_FAIL_DEST:-}" ]]; then
    printf 'rsync: simulated failure for %s\n' "$dest" >&2
    exit 23
fi
RSYNC
    chmod 0755 "$bin_dir/rsync"
}

test::install_hanging_tar() {
    local -r bin_dir="$1"; shift

    mkdir -p "$bin_dir"

    cat > "$bin_dir/tar" <<'TAR'
#!/usr/bin/env bash
set -euo pipefail

sleep "${TEST_HANG_SECONDS:-5}"
TAR
    chmod 0755 "$bin_dir/tar"
}

test::install_coreutils_without_imagemagick() {
    local -r bin_dir="$1"; shift
    local command_path
    local name
    local -a names=(
        basename
        bash
        cp
        date
        dirname
        find
        grep
        mkdir
        mktemp
        rm
        sed
        sort
        stat
        tac
        tar
        wc
    )

    mkdir -p "$bin_dir"

    for name in "${names[@]}"; do
        command_path=$(command -v "$name")
        ln -s "$command_path" "$bin_dir/$name"
    done
}

test::generate_fixture_images() {
    local -r incoming_dir="$1"; shift

    mkdir -p "$incoming_dir"
    "$TEST_IMAGEMAGICK" -size 160x90 xc:red \
        "$incoming_dir/01-landscape.jpg"
    "$TEST_IMAGEMAGICK" -size 90x160 xc:blue \
        "$incoming_dir/02-portrait.jpg"
    "$TEST_IMAGEMAGICK" -size 120x120 xc:green \
        "$incoming_dir/03-square.jpg"
    "$TEST_IMAGEMAGICK" -size 100x80 xc:yellow \
        "$incoming_dir/04 filename with spaces.jpg"
    "$TEST_IMAGEMAGICK" -size 140x90 xc:purple \
        "$incoming_dir/05-extra.jpg"
    "$TEST_IMAGEMAGICK" -size 150x90 xc:orange \
        "$incoming_dir/06-extra.jpg"
}

test::write_album_config() {
    local -r config_file="$1"; shift
    local -r incoming_dir="$1"; shift
    local -r dist_dir="$1"; shift
    local -r title="$1"; shift
    local -r maxpreviews="$1"; shift

    {
        printf 'TITLE=%q\n' "$title"
        printf 'THUMBHEIGHT=30\n'
        printf 'HEIGHT=120\n'
        printf 'MAXPREVIEWS=%q\n' "$maxpreviews"
        printf 'IMAGE_JOBS=3\n'
        printf 'INCOMING_DIR=%q\n' "$incoming_dir"
        printf 'DIST_DIR=%q\n' "$dist_dir"
        printf 'TEMPLATE_DIR=%q/share/templates/default\n' "$TEST_REPO_ROOT"
        printf 'SPLASH_PAGE=yes\n'
        printf 'TARBALL_INCLUDE=no\n'
    } > "$config_file"
}

# Assert dist/status.json has the expected monitoring shape and values.
#
# status.json is the minimal sidecar an external monitor polls for page age:
#   { "generated_at": { "human_readable": "...", "unix_epoch": <int> },
#     "image_count": <int>, "total_size_bytes": <int> }
#
# image_count and total_size_bytes must match the supported incoming images so
# the sidecar stays consistent with the album source. When expect_epoch is
# 'seeded', the timestamp must be pinned to the Unix epoch (reproducible build);
# otherwise (expect_epoch='live') unix_epoch must be a non-negative integer and
# human_readable must parse as a real UTC timestamp, but no exact value is
# pinned (the run happens at wall-clock time).
test::assert_status_metadata() {
    local -r status_file="$1"; shift
    local -r incoming_dir="$1"; shift
    local -r expect_epoch="$1"; shift

    python3 - \
        "$status_file" \
        "$incoming_dir" \
        "$expect_epoch" <<'PY'
import datetime
import json
import pathlib
import sys

status_file, incoming_dir, expect_epoch = sys.argv[1:]

status = json.loads(pathlib.Path(status_file).read_text())
required = {"generated_at", "image_count", "total_size_bytes"}
missing = sorted(required - set(status))
assert not missing, f"missing status keys: {missing}"
extra = sorted(set(status) - required)
assert not extra, f"unexpected status keys: {extra}"

generated_at = status["generated_at"]
assert isinstance(generated_at, dict), "generated_at must be an object"
assert set(generated_at) == {"human_readable", "unix_epoch"}, \
    f"generated_at keys: {sorted(generated_at)}"
assert isinstance(generated_at["human_readable"], str), \
    "human_readable must be a string"
assert isinstance(generated_at["unix_epoch"], int), \
    "unix_epoch must be an integer"
assert generated_at["unix_epoch"] >= 0, "unix_epoch must be non-negative"

if expect_epoch == "seeded":
    assert generated_at["unix_epoch"] == 0, \
        f"seeded epoch expected 0, got {generated_at['unix_epoch']}"
    assert generated_at["human_readable"] == "1970-01-01 00:00:00 UTC", \
        f"seeded human_readable: {generated_at['human_readable']!r}"
else:
    datetime.datetime.strptime(
        generated_at["human_readable"], "%Y-%m-%d %H:%M:%S UTC"
    )
    assert generated_at["unix_epoch"] > 0, \
        f"live epoch expected > 0, got {generated_at['unix_epoch']}"

incoming_path = pathlib.Path(incoming_dir)
supported = {".gif", ".jpeg", ".jpg", ".png", ".webp"}
images = [
    p for p in incoming_path.iterdir()
    if p.is_file() and p.suffix.lower() in supported
]
assert status["image_count"] == len(images), \
    f"image_count {status['image_count']} != {len(images)}"
assert status["total_size_bytes"] == sum(p.stat().st_size for p in images), \
    f"total_size_bytes {status['total_size_bytes']} != " \
    f"{sum(p.stat().st_size for p in images)}"
PY
}

# Assert that every same-site URL in the pages below root_dir/dist requests an
# existing file. URLs are resolved the way a browser does it (a raw "#" or "?"
# ends the path), so a photo name that is not encoded as a path segment shows up
# as a request for a missing file. Every photo in root_dir/incoming must be
# reached through each kind of photo URL, and the id/alt labels must still carry
# the original filenames.
test::assert_photo_urls_resolve() {
    local -r root_dir="$1"; shift

    python3 - "$root_dir" <<'PY'
import collections
import html
import pathlib
import re
import sys
from urllib.parse import unquote, urljoin, urlsplit

root = pathlib.Path(sys.argv[1])
names = {photo.name for photo in (root / "incoming").iterdir()}
found = collections.defaultdict(set)
missing = []

for page in sorted(root.glob("dist/**/*.html")):
    page_path = page.relative_to(root).as_posix()
    text = page.read_text(encoding="utf-8")
    for label in re.findall(r"(?:id|alt)='(.*?)'", text):
        found["label"].add(html.unescape(label))
    for kind, _, raw in re.findall(r"""(src=|href=|url\()(['"])(.*?)\2""", text):
        link = urljoin(f"https://album.test/{page_path}", html.unescape(raw))
        url = urlsplit(link)
        if url.netloc != "album.test":
            continue
        target = root / unquote(url.path).lstrip("/")
        found[kind + target.parent.name].add(target.name)
        if not target.is_file():
            missing.append(f"{page_path}: {raw} -> {target.relative_to(root)}")

assert not missing, "URLs requesting missing files:\n" + "\n".join(missing)
for kind in ("label", "src=photos", "href=photos", "src=thumbs",
             "url(blurs", "href=incoming"):
    assert found[kind] == names, f"{kind}: {sorted(found[kind])}"
PY
}
