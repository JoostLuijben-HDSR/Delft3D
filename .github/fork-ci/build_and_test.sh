#!/usr/bin/env bash
# Runs inside the delft3d-ci-deps image with the repository mounted at /src.
# 1. Builds the D-Flow FM kernel unit tests and the D-Flow FM BMI library (Debug).
# 2. Runs all D-Flow FM kernel unit tests, with the fix and (step 4) on main, and compares them.
# 3. Runs the BMI observation check with this branch (expects "updated").
# 4. Rebuilds the library with the two source files from main and runs the check again (expects "stale").
source /etc/bashrc
set -eo pipefail

export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:$PKG_CONFIG_PATH
export LD_LIBRARY_PATH=/usr/local/lib:$LD_LIBRARY_PATH
export CMAKE_PREFIX_PATH=/usr/local:$CMAKE_PREFIX_PATH
export CMAKE_INCLUDE_PATH=/usr/local/include:$CMAKE_INCLUDE_PATH
export CMAKE_LIBRARY_PATH=/usr/local/lib:$CMAKE_LIBRARY_PATH

cd /src
git config --global --add safe.directory /src
RESULTS=/src/ci-results
mkdir -p "$RESULTS"
SUMMARY="$RESULTS/summary.md"
KERNEL=src/engines_gpl/dflowfm/packages/dflowfm_kernel/src/dflowfm_kernel/prepost/updatevaluesonobservationstations.f90
BMI=src/engines_gpl/dflowfm/packages/dflowfm_lib/src/unstruc_bmi.F90
# This commit merges the CI files (first parent) with the PR branch (second parent). The PR branch
# is itself a merge with Deltares main, so main is the second parent of that merge.
FIX_COMMIT=$(git rev-parse HEAD^2)
MAIN_COMMIT=$(git rev-parse HEAD^2^2)
{
    echo "## D-Flow FM build and tests (Linux, Intel oneAPI, Debug)"
    echo
    echo "- Fix commit: \`$FIX_COMMIT\`"
    echo "- Deltares main: \`$MAIN_COMMIT\`"
    echo
} > "$SUMMARY"


echo "::group::Conan install and CMake configure"
python run_conan.py initialize external --ci
python build.py --config fm-suite --build-type Debug --build-dir build --install-dir install --keep-build --ci --build-dependencies
echo "::endgroup::"

conanrun=$(find build/conan -name conanrun.sh | head -1)
if [ -n "$conanrun" ]; then
    source "$conanrun"
fi

echo "::group::Build kernel unit tests and BMI library"
set +e
cmake --build build --target test_dflowfm_kernel_gtest dflowfm_dll --parallel "$(nproc)" > "$RESULTS/build.log" 2>&1
build_rc=$?
set -e
grep -aE "Built target|error #|Error " "$RESULTS/build.log" | tail -n 60
echo "::endgroup::"
if [ "$build_rc" -ne 0 ]; then
    echo "Build failed; last lines of the build log:"
    tail -n 80 "$RESULTS/build.log"
    echo "- Build of test_dflowfm_kernel_gtest and dflowfm_dll: **FAILED** (see build.log)" >> "$SUMMARY"
    exit 1
fi
echo "- Build of test_dflowfm_kernel_gtest and dflowfm_dll: **passed**" >> "$SUMMARY"

TEST_EXE=$(find build -type f -name test_dflowfm_kernel_gtest -perm -u+x | head -1)
LIB=$(find build -type f -name 'libdflowfm.so*' | head -1)
echo "Test executable: $TEST_EXE"
echo "Library: $LIB"

status=0

echo "::group::New test: test_observations.test_invalidate_observation_cache"
if (cd "$(dirname "$TEST_EXE")" && ./test_dflowfm_kernel_gtest --gtest_filter='test_observations.*' 2>&1 | tee "$RESULTS/observations_tests.log"; exit "${PIPESTATUS[0]}"); then
    echo "- test_observations (incl. test_invalidate_observation_cache): **passed**" >> "$SUMMARY"
else
    echo "- test_observations (incl. test_invalidate_observation_cache): **FAILED**" >> "$SUMMARY"
    status=1
fi
echo "::endgroup::"

# Runs the whole kernel test suite. When a test makes the executable stop (no OK/FAILED line for it),
# it is noted, excluded and the rest is run again, so that one crash does not hide the other results.
# Sets the arrays crashed and failed, and passed_count. $1 is a tag for the log file names.
run_suite() {
    local tag=$1
    local round filter log rc last_run
    crashed=()
    failed=()
    for round in 1 2 3 4 5 6 7 8 9 10; do
        if [ ${#crashed[@]} -eq 0 ]; then
            filter="*"
        else
            filter="-$(IFS=:; echo "${crashed[*]}")"
        fi
        log="$RESULTS/kernel_tests_${tag}_round$round.log"
        rc=0
        (cd "$(dirname "$TEST_EXE")" && ./test_dflowfm_kernel_gtest --gtest_filter="$filter") > "$log" 2>&1 || rc=$?
        if [ $rc -eq 0 ]; then
            break
        fi
        # -a: the log can contain binary bytes; without it grep prints "Binary file ... matches".
        mapfile -t round_failed < <(grep -aoE '^\[  FAILED  \] [A-Za-z0-9_]+\.[A-Za-z0-9_]+' "$log" | awk '{print $4}' | sort -u)
        failed+=("${round_failed[@]}")
        last_run=$(grep -aoE '^\[ RUN      \] [A-Za-z0-9_]+\.[A-Za-z0-9_]+' "$log" | tail -1 | awk '{print $4}' || true)
        if [ -n "$last_run" ] && ! grep -aqE "^\[ +(OK|FAILED) +\] ${last_run}( |\$)" "$log"; then
            echo "[$tag] Test $last_run stopped the test executable (exit code $rc); excluding it and continuing."
            crashed+=("$last_run")
            continue
        fi
        break
    done
    mapfile -t failed < <(printf '%s\n' "${failed[@]}" | sed '/^$/d' | sort -u)
    passed_count=$(cat "$RESULTS"/kernel_tests_${tag}_round*.log | grep -aoE '^\[       OK \] [A-Za-z0-9_]+\.[A-Za-z0-9_]+' | awk '{print $4}' | sort -u | wc -l || true)
    echo "[$tag] Passed: $passed_count; failed: ${failed[*]:-none}; stopped the executable: ${crashed[*]:-none}"
}

# Runs one test on its own; prints "pass" when it ran and printed an OK line, otherwise "fail".
run_alone() {
    local t=$1
    local log=$2
    local rc=0
    (cd "$(dirname "$TEST_EXE")" && ./test_dflowfm_kernel_gtest --gtest_filter="$t") > "$log" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ] && grep -aqE "^\[ +OK +\] ${t}( |\$)" "$log"; then
        echo pass
    else
        echo fail
    fi
}

echo "::group::All D-Flow FM kernel unit tests (with the fix)"
run_suite fix
fix_crashed=("${crashed[@]}")
fix_failed=("${failed[@]}")
fix_passed=$passed_count
fix_problems=("${fix_crashed[@]}" "${fix_failed[@]}")
declare -A fix_alone
for t in "${fix_problems[@]}"; do
    fix_alone[$t]=$(run_alone "$t" "$RESULTS/alone_fix_$t.log")
done
echo "- All D-Flow FM kernel unit tests with the fix: $fix_passed passed; failed: ${fix_failed[*]:-none}; stopped the executable: ${fix_crashed[*]:-none}" >> "$SUMMARY"
echo "::endgroup::"

run_check() {
    local expect=$1
    local label=$2
    local model=/tmp/model_$expect
    rm -rf "$model"
    cp -r examples/dflowfm/01_dflowfm_sequential/dflowfm "$model"
    if (cd "$model" && python /src/.github/fork-ci/bmi_observation_check.py "/src/$LIB" f34.mdu --expect "$expect" 2>&1 | tee "$RESULTS/bmi_check_$expect.log"; exit "${PIPESTATUS[0]}"); then
        echo "- BMI check on $label (expected \"$expect\"): **as expected** — $(grep -aE 'before|after' "$RESULTS/bmi_check_$expect.log" | tr '\n' ';')" >> "$SUMMARY"
    else
        echo "- BMI check on $label (expected \"$expect\"): **NOT as expected** — see bmi_check_$expect.log" >> "$SUMMARY"
        status=1
    fi
}

echo "::group::BMI observation check with the fix"
run_check updated "this branch (with fix)"
echo "::endgroup::"

echo "::group::Rebuild with the Deltares main version of the changed files"
TESTFILE=src/engines_gpl/dflowfm/packages/dflowfm_kernel/test/src/test_observations.f90
git show "$MAIN_COMMIT:$KERNEL" > "$KERNEL"
git show "$MAIN_COMMIT:$BMI" > "$BMI"
git show "$MAIN_COMMIT:$TESTFILE" > "$TESTFILE"
main_built=1
cmake --build build --target test_dflowfm_kernel_gtest dflowfm_dll --parallel "$(nproc)" > "$RESULTS/build_main_variant.log" 2>&1 || main_built=0
if [ "$main_built" -eq 0 ]; then
    echo "- Rebuild with the main version of the changed files: **FAILED** (see build_main_variant.log)" >> "$SUMMARY"
    status=1
fi
echo "::endgroup::"

if [ "$main_built" -eq 1 ]; then
    echo "::group::All D-Flow FM kernel unit tests (Deltares main)"
    run_suite main
    main_problems=" ${crashed[*]} ${failed[*]} "
    echo "- All D-Flow FM kernel unit tests on Deltares main: $passed_count passed; failed: ${failed[*]:-none}; stopped the executable: ${crashed[*]:-none}" >> "$SUMMARY"
    for t in "${fix_problems[@]}"; do
        main_alone=$(run_alone "$t" "$RESULTS/alone_main_$t.log")
        if [[ "$main_problems" != *" $t "* ]]; then
            echo "- $t: fails in the full suite with the fix, but not on Deltares main: **REGRESSION**" >> "$SUMMARY"
            status=1
        elif [ "${fix_alone[$t]}" = fail ] && [ "$main_alone" = pass ]; then
            echo "- $t: fails on its own with the fix, passes on its own on Deltares main: **REGRESSION**" >> "$SUMMARY"
            status=1
        else
            echo "- $t: same result on Deltares main (in the full suite; on its own: fix ${fix_alone[$t]}, main $main_alone), not caused by the fix" >> "$SUMMARY"
        fi
    done
    echo "::endgroup::"

    echo "::group::BMI observation check on Deltares main"
    run_check stale "Deltares main (without fix)"
    echo "::endgroup::"
fi
git checkout -- "$KERNEL" "$BMI" "$TESTFILE"

cat "$SUMMARY"
exit $status
