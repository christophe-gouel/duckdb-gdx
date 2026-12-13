#pragma once

#include "duckdb/common/error_data.hpp"

#include <exception>
#include <string>

namespace duckdb {
namespace gdx {

// Returns the plain message of an exception, whatever its origin.
//
// Catch std::exception rather than duckdb::Exception around calls into the host: a loadable extension statically
// links its own copy of DuckDB with hidden visibility, so exceptions thrown by the host (e.g., its file system) do not
// match the extension's duckdb::Exception type. ErrorData extracts the plain message from DuckDB's (possibly JSON)
// what() string, and falls back to what() for other exceptions.
inline std::string ExceptionMessage(const std::exception &ex) {
	return ErrorData(ex).RawMessage();
}

} // namespace gdx
} // namespace duckdb
