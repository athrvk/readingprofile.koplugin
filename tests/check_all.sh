#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Every check that runs on a PC (Linux, or WSL on Windows). Needs luajit.
#
#   sh tests/check_all.sh
#   KOREADER_DIR=/path/to/koreader sh tests/check_all.sh
#
# KOREADER_DIR is a KOReader desktop install: the folder with reader.lua.
# Without it the plugin tests are skipped, and the script says so. Nothing is
# written to that folder: KO_HOME is a scratch folder, removed at the end.
# All checks run even after a failure; the exit code is 1 if any failed.
#
# The names in the lists below hold no spaces or wildcards, so splitting is safe:
# shellcheck disable=SC2013

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd) || exit 1
cd "$root" || exit 1

failed=0
problem() {
    echo "FAIL $1"
    failed=1
}

if ! command -v luajit >/dev/null 2>&1; then
    echo "FAIL luajit not found"
    exit 1
fi

scratch=$(mktemp -d) || exit 1
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

find . -name .git -prune -o -name private -prune -o -name '*.lua' -print | sort > "$scratch/lua"
find . -name .git -prune -o -name private -prune -o -name '*.sh' -print | sort > "$scratch/sh"

# 1. Syntax, licence line, globals ------------------------------------------

pure="schema constants textstats pageview classify speedmodel eta jsonl language phrases tally form types habits finish labels csv tells story panel trial nn sessionend ranges pagetime backmatter compare doze heartbeat fit tonight elsewhere"

# Names a file may read as globals. Nothing may be written as a global.
base="assert error getmetatable ipairs math next pairs pcall rawequal rawget rawset
 require select setmetatable string table tonumber tostring type unpack xpcall"
koreader="$base G_defaults G_reader_settings _G collectgarbage debug io jit os package print"
tools="$base _G arg collectgarbage debug dofile io jit loadfile loadstring os package print"
tests="$tools G_defaults G_reader_settings TEST_ROOT assert_eq assert_near assert_error each_case"

count=0
while IFS= read -r file; do
    count=$((count + 1))

    head -n 3 "$file" | grep -q 'SPDX-License-Identifier: AGPL-3\.0-or-later' ||
        problem "$file: no SPDX line in the first 3 lines"

    if ! luajit -bl "$file" > "$scratch/code" 2> "$scratch/error"; then
        problem "$file: $(head -n 1 "$scratch/error")"
        continue
    fi

    is_pure=no
    for name in $pure; do
        [ "$file" = "./readingprofile_$name.lua" ] && is_pure=yes
    done
    case $file in
        ./tests/*) allowed=$tests ;;
        ./tools/*) allowed=$tools ;;
        *) if [ $is_pure = yes ]; then allowed=$base; else allowed=$koreader; fi ;;
    esac
    # One line, so the match on " name " below works.
    allowed=$(echo "$allowed" | tr '\n' ' ' | tr -s ' ')

    for name in $(sed -n 's/^.* GSET .*; "\(.*\)"$/\1/p' "$scratch/code" | sort -u); do
        problem "$file: writes the global '$name'"
    done
    for name in $(sed -n 's/^.* GGET .*; "\(.*\)"$/\1/p' "$scratch/code" | sort -u); do
        case " $allowed " in
            *" $name "*) ;;
            *) problem "$file: uses the global '$name'" ;;
        esac
    done

    # Pure modules may load only each other and LuaJIT's own bit and ffi.
    if [ $is_pure = yes ]; then
        for name in $(sed -n 's/.*require *(* *["'\'']\([^"'\'']*\)["'\''].*/\1/p' "$file" | sort -u); do
            case $name in
                bit | ffi) ;;
                readingprofile_*)
                    case " $pure " in
                        *" ${name#readingprofile_} "*) ;;
                        *) problem "$file: a pure module loads $name" ;;
                    esac ;;
                *) problem "$file: a pure module loads $name" ;;
            esac
        done
    fi
done < "$scratch/lua"
echo "checked $count Lua files"

while IFS= read -r file; do
    head -n 3 "$file" | grep -q 'SPDX-License-Identifier: AGPL-3\.0-or-later' ||
        problem "$file: no SPDX line in the first 3 lines"
    sh -n "$file" || problem "$file: syntax"
done < "$scratch/sh"

# 2. Pure logic ---------------------------------------------------------------

# LOGIC="tally story" runs only these specs, for a check in several parts.
# shellcheck disable=SC2086
luajit tests/test_logic.lua ${LOGIC:-} || problem "logic tests"

# The template is up to date, and every translation can be used as it is.
luajit tools/make_pot.lua --check || problem "translations"

# 3. Inside KOReader's Lua environment ----------------------------------------

if [ -z "${KOREADER_DIR:-}" ]; then
    echo "SKIPPED plugin tests: KOREADER_DIR is not set"
elif [ ! -x "$KOREADER_DIR/luajit" ] || [ ! -f "$KOREADER_DIR/setupkoenv.lua" ]; then
    problem "plugin tests: KOREADER_DIR is not a KOReader folder"
else
    mkdir "$scratch/home"
    (cd "$KOREADER_DIR" && KO_HOME="$scratch/home" ./luajit "$root/tests/test_plugin.lua") ||
        problem "plugin tests"
    # The replay tool's SQLite tests need KOReader's libraries, too.
    (cd "$KOREADER_DIR" && KO_HOME="$scratch/home" ./luajit "$root/tests/test_plugin.lua" "$root/tests/logic/replay.lua") ||
        problem "replay tests with SQLite"
fi

if [ $failed -ne 0 ]; then
    echo "check_all: FAILED"
    exit 1
fi
echo "check_all: ok"
