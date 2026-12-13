PROJ_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))

# Configuration of extension
EXT_NAME=gdx
EXT_CONFIG=${PROJ_DIR}extension_config.cmake

# Workaround for GCC linker errors with DuckDB on Linux:
#
# DuckDB v1.x defaulted to C++11 (CMAKE_CXX_STANDARD=11); since v2.0 it requires and
# defaults to C++17, so the CMAKE_CXX_STANDARD flag below is redundant there but kept
# harmless for builds against older DuckDB versions. In C++11, static constexpr data
# members are NOT inline variables, and GCC may optimize away their out-of-class
# definitions while other translation units still emit references to them, causing
# "undefined reference" errors (e.g. ColumnWriter::PARQUET_DEFINE_VALID).
# Additionally, GCC emits strong (non-COMDAT) symbols for these members, causing
# "multiple definition" errors when the same symbol exists in both libduckdb_static.a
# and extension .a files.
#
# Fixes are applied via the cmake command line (EXT_FLAGS) since the extension
# CMakeLists.txt is processed too late (DuckDB core targets are already configured):
#
# 1. CMAKE_CXX_STANDARD=17: Makes static constexpr members implicitly inline variables.
#    The compiler emits them as weak/COMDAT symbols in every TU that uses them, and the
#    linker merges duplicates correctly. Fixes both undefined reference and multiple
#    definition issues at their root cause.
#    Note: DISABLE_UNITY=1 was previously also set here, but it caused DuckDB core files
#    (e.g. allocator_jemalloc.cpp in v1.5.3) to fail compilation due to missing includes
#    that were previously satisfied by unity-build neighbors. With C++17, static constexpr
#    members are implicitly inline, so unity builds no longer cause symbol issues.
#
# 2. --allow-multiple-definition (Linux only): Tells the GNU linker to accept the first
#    definition and silently ignore duplicates, as a safety net for any remaining
#    strong-symbol conflicts.
#
# 3. _HAS_STD_BYTE=0 (Windows only): C++17 introduces std::byte which conflicts with
#    the Windows SDK's 'typedef unsigned char byte' in rpcndr.h, causing C2872 ambiguous
#    symbol errors. This disables std::byte in MSVC's standard library headers.
#    It is passed through CMAKE_CXX_FLAGS_INIT, not CMAKE_CXX_FLAGS: setting CMAKE_CXX_FLAGS
#    replaces CMake's MSVC defaults (/DWIN32 /D_WINDOWS /GR /EHsc), whereas CMake appends
#    them to CMAKE_CXX_FLAGS_INIT. Without /EHsc, MSVC compiles C++ exception handling
#    without unwind semantics (warning C4530) and Catch2 in DuckDB's unittest disables
#    exceptions, which since DuckDB v2.0 makes `unittest --list-tests` terminate on Windows.
EXT_FLAGS=-DCMAKE_CXX_STANDARD=17
ifeq ($(shell uname -s),Linux)
EXT_FLAGS += -DCMAKE_EXE_LINKER_FLAGS="-Wl,--allow-multiple-definition" -DCMAKE_SHARED_LINKER_FLAGS="-Wl,--allow-multiple-definition"
endif
# C++17 introduces std::byte which conflicts with Windows SDK's 'typedef unsigned char byte'
# in rpcndr.h. Disable std::byte on MSVC to resolve the ambiguous symbol error.
ifeq ($(OS),Windows_NT)
EXT_FLAGS += -DCMAKE_CXX_FLAGS_INIT="-D_HAS_STD_BYTE=0"
endif

# Since DuckDB v2.0, the build no longer derives its version from `git describe`: unless DUCKDB_VERSION
# (or OVERRIDE_GIT_DESCRIBE) is set, every build is a dev build stamped with the commit hash, and the
# extension cannot be loaded by released DuckDB clients (CLI, Python, ...). CI sets DUCKDB_VERSION from
# the workflow's duckdb_version; for local builds, default it to the release tag the duckdb submodule
# is checked out at (empty, hence a dev build, if it is not at a tag).
# Simply expanded (:=) so that `git describe` runs once, not on every expansion of the exported variable.
ifeq ($(origin DUCKDB_VERSION),undefined)
DUCKDB_VERSION := $(shell git -C duckdb describe --tags --exact-match --match 'v*.*.*' 2>/dev/null)
endif
ifeq ($(strip $(DUCKDB_VERSION)$(OVERRIDE_GIT_DESCRIBE)),)
$(warning DUCKDB_VERSION is empty (duckdb submodule not at a release tag): building a dev build that released DuckDB clients cannot load)
endif
export DUCKDB_VERSION

# Only collect SQL logic tests from test/sql. The default (test/) makes the DuckDB test runner pick up
# any file ending in .test, e.g. pytest's legacy `py.test` launcher in test/integration/python/.venv/bin.
TESTS_BASE_DIRECTORY = test/sql/

# Include the Makefile from extension-ci-tools
include extension-ci-tools/makefiles/duckdb_extension.Makefile

# Override format targets from extension-ci-tools to exclude .venv and node_modules.
# The upstream targets use '--directories src test' which recurses into
# test/integration/python/.venv and test/wasm/node_modules and tries to format
# thousands of third-party library files.
FORMAT_DIRS=src test/sql test/unit test/integration/python/tests

# Delegate to DuckDB's own format targets, as the upstream extension-ci-tools targets do. They run
# format.py from a dedicated venv with the pinned formatters (black 24, cmake-format, clang-format 11.0.1).
# Since DuckDB v2.0, format.py puts its interpreter's directory first on PATH, so running it with the
# system python3 (as CI does) picks the system clang-format (e.g. 14 on Ubuntu) and fails the version check.
# The venv is kept in this repo's (ignored) .cache/ rather than inside the duckdb submodule.
FORMAT_VENV_DIR=$(PROJ_DIR).cache/format-venv
# Python used to create that venv: cmake-format 0.6.13 crashes on Python >= 3.15, so prefer an older
# interpreter found by uv when available (only used when the venv does not exist yet).
FORMAT_VENV_PYTHON ?= $(or $(shell uv python find '>=3.10,<3.15' 2>/dev/null),python3)
FORMAT_ARGS=T="--workdir $(PROJ_DIR) --directories $(FORMAT_DIRS)" FORMAT_VENV="$(FORMAT_VENV_DIR)" \
	PYTHON="$(FORMAT_VENV_PYTHON)"

format-check:
	$(MAKE) -C duckdb format-check $(FORMAT_ARGS)

format:
	$(MAKE) -C duckdb format-fix $(FORMAT_ARGS)

format-fix:
	$(MAKE) -C duckdb format-fix $(FORMAT_ARGS)

format-main:
	$(MAKE) -C duckdb format-main $(FORMAT_ARGS)

# Used to run Python helper scripts: uv if available, otherwise python3
FORMAT_CMD=$(if $(shell which uv 2>/dev/null),uv run,python3)

wasm_pre_build_step:
	@if [ -n "$(EMSDK)" ] && [ ! -f "$(EMSDK)/upstream/emscripten/cache/sysroot/include/zlib.h" ]; then \
		$(FORMAT_CMD) "$(EMSDK)/upstream/emscripten/embuilder.py" build zlib; \
	fi

# Clean cached gdx extension files to avoid stale symbol issues
wasm_clean_cache:
	@echo "Cleaning cached gdx extensions..."
	@rm -rf ~/.duckdb/extensions/ 2>/dev/null || true

# Override wasm_eh to clean cache before building
wasm_eh: wasm_clean_cache