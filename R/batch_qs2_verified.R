# --- verified qs2 write ------------------------------------------------------

# The number of times `.batch_qs2_save_verified()` writes the bytes before it
# stops with an error.
.BATCH_QS2_WRITE_TRIES <- 3L

#' Write an object to a qs2 file and verify the bytes on disk
#'
#' Serializes `object` once with [qs2::qs_serialize()], writes the bytes to
#' `path`, reads them back with `.batch_read_back()` and compares them. A
#' mismatch causes a new write to the same `path`. After
#' `.BATCH_QS2_WRITE_TRIES` writes that do not match, the function stops.
#'
#' @param object Object to serialize.
#' @param path File to write. The caller renames it into place afterwards.
#' @param what Prefix of the error message, for example
#'   `"write_qs2_atomically():"`.
#' @param ... Passed to [qs2::qs_serialize()] (`compress_level`, `shuffle`,
#'   `nthreads`).
#' @return `path`, invisibly.
#' @noRd
.batch_qs2_save_verified <- function(object, path, what, ...) {
  bytes <- qs2::qs_serialize(object, ...)
  for (i in seq_len(.BATCH_QS2_WRITE_TRIES)) {
    writeBin(bytes, path)
    # One byte more than was written, so that a file longer than `bytes` also
    # reads back as a mismatch.
    got <- .batch_read_back(path, length(bytes) + 1)
    if (identical(got, bytes)) {
      return(invisible(path))
    }
  }
  stop(
    what,
    " the bytes read back from ",
    path,
    " did not match the bytes written, after ",
    .BATCH_QS2_WRITE_TRIES,
    " writes",
    call. = FALSE
  )
}

#' Read at most `n` bytes of a file, past the page cache on Linux
#'
#' On Linux with `dd` available, it reads through `dd iflag=direct`. The bytes
#' then come from the server or the disk, not from the page cache of this host.
#' In every other case, and when `dd` exits non-zero, it falls back to
#' [readBin()] with no warning and no message. It returns a short read as it
#' is, and the caller counts it as a mismatch. It never calls `file.size()`.
#'
#' @param path File to read.
#' @param n Number of bytes to read at most.
#' @return A raw vector.
#' @noRd
.batch_read_back <- function(path, n) {
  if (Sys.info()[["sysname"]] == "Linux" && nzchar(Sys.which("dd"))) {
    # `2>/dev/null` keeps the fallback silent: dd writes nothing to stderr.
    cmd <- paste0(
      "dd if=",
      shQuote(path),
      " iflag=direct bs=8M status=none 2>/dev/null"
    )
    con <- pipe(cmd, "rb")
    got <- readBin(con, "raw", n)
    # `close()` on a pipe returns the wait status: 0 on success, 256 for exit
    # 1. So test `!= 0`, never `== 1`.
    if (close(con) != 0L) {
      return(readBin(path, "raw", n))
    }
    return(got)
  }
  return(readBin(path, "raw", n))
}
