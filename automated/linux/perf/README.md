# Perf tests

Set `TESTPROG_URL` to test a prebuilt perf archive, such as TuxMake's
`perf.tar.xz`. It must contain `usr/bin/perf` and `usr/libexec/perf-core`.
The runner uses these installed files from a private directory.

Bundled library directories under `usr/lib` are added to the library search
path. Other runtime packages are installed on Debian or Ubuntu unless
`SKIP_INSTALL=true`; in that case, provide them in the rootfs.

Without `TESTPROG_URL`, the existing distro perf path is used. A startup check
reports missing libraries before any functional tests run.

`SKIP_TEST_NAMES` accepts one exact test name per line, as `perf test list` has
it. If perf has no `--skip-name` option then the numbers of the tests are looked
up for `--skip`, which can only leave out whole tests and not parts of one.
A name that perf doesn't have is reported as skipped, so that one list can be
used with several versions. With `--skip-name` it is up to perf.
Leave it empty to run without CI exclusions.

Results are only sent once perf has finished. Set `TEST_TIMEOUT` to a number of
seconds that is less than the job allows, so that a test that hangs doesn't
lose the results of those before it. `perf_test_timeout` fails if it was needed.

Newer versions of perf also stop each test that takes too long, by default after
120 seconds. Set `PER_TEST_TIMEOUT` for another limit on slow boards. It does
nothing if perf has no `--timeout` option.
