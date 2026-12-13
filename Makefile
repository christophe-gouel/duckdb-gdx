PROJ_DIR := $(dir $(abspath $(lastword $(MAKEFILE_LIST))))

# Configuration of extension
EXT_NAME=gdx
EXT_CONFIG=${PROJ_DIR}extension_config.cmake

# Platform-specific build flags.
#
# They are applied via the cmake command line (EXT_FLAGS) since the extension
# CMakeLists.txt is processed too late (DuckDB core targets are already configured).
# DuckDB v2.0 requires and defaults to C++17, so CMAKE_CXX_STANDARD no longer needs to be
# forced here: static constexpr data members are implicitly inline variables, which avoids
# the GCC "undefined reference" / "multiple definition" errors seen with C++11 builds.
#
# 1. --allow-multiple-definition (Linux only): Tells the GNU linker to accept the first
#    definition and silently ignore duplicates, as a safety net for any remaining
#    strong-symbol conflicts between libduckdb_static.a and the extension .a files.
#
# 2. _HAS_STD_BYTE=0 (Windows only): C++17 introduces std::byte which conflicts with
#    the Windows SDK's 'typedef unsigned char byte' in rpcndr.h, causing C2872 ambiguous
#    symbol errors. This disables std::byte in MSVC's standard library headers.
#    It is passed through CMAKE_CXX_FLAGS_INIT, not CMAKE_CXX_FLAGS: setting CMAKE_CXX_FLAGS
#    replaces CMake's MSVC defaults (/DWIN32 /D_WINDOWS /GR /EHsc), whereas CMake appends
#    them to CMAKE_CXX_FLAGS_INIT. Without /EHsc, MSVC compiles C++ exception handling
#    without unwind semantics (warning C4530) and Catch2 in DuckDB's unittest disables
#    exceptions, which since DuckDB v2.0 makes `unittest --list-tests` terminate on Windows.
EXT_FLAGS=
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
# Resolve the default when recipes run, so a preceding set_duckdb_version in the same
# invocation can change the checkout before the build reads its version.
export DUCKDB_VERSION ?= $(shell git -C duckdb describe --tags --exact-match --match 'v*.*.*' 2>/dev/null)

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

# Runs Python helper scripts: uv if available, otherwise python3
PYTHON_RUN=$(if $(shell which uv 2>/dev/null),uv run,python3)

wasm_pre_build_step:
	@if [ -n "$(EMSDK)" ] && [ ! -f "$(EMSDK)/upstream/emscripten/cache/sysroot/include/zlib.h" ]; then \
		$(PYTHON_RUN) "$(EMSDK)/upstream/emscripten/embuilder.py" build zlib; \
	fi

# Clean cached gdx extension files to avoid stale symbol issues
wasm_clean_cache:
	@echo "Cleaning cached gdx extensions..."
	@rm -rf ~/.duckdb/extensions/ 2>/dev/null || true

# Override wasm_eh to clean cache before building
wasm_eh: wasm_clean_cache