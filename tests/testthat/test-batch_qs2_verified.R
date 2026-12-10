# .batch_qs2_save_verified() and .batch_read_back(): the verified qs2 write
# that write_qs2_atomically() uses.

test_that(".batch_qs2_save_verified() writes the bytes of qs2::qs_serialize()", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "x.qs2")
  x <- list(a = 1:10, b = "two")

  res <- withVisible(.batch_qs2_save_verified(x, path, "test:"))

  expect_identical(res$value, path)
  expect_false(res$visible)
  expected <- qs2::qs_serialize(x)
  expect_identical(readBin(path, "raw", length(expected) + 1), expected)
  expect_identical(qs2::qs_read(path), x)

  # `...` reaches qs2::qs_serialize().
  .batch_qs2_save_verified(x, path, "test:", compress_level = 1L)
  expected1 <- qs2::qs_serialize(x, compress_level = 1L)
  expect_identical(readBin(path, "raw", length(expected1) + 1), expected1)
})

test_that("a lost 2 MiB block on the first read-back causes a second write", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "x.qs2")
  set.seed(1)
  x <- stats::runif(5e5)
  expect_gt(length(qs2::qs_serialize(x)), 2097152)

  real_read_back <- .batch_read_back
  real_write_bin <- base::writeBin
  read_calls <- 0L
  write_cons <- list()

  testthat::local_mocked_bindings(
    .batch_read_back = function(path, n) {
      read_calls <<- read_calls + 1L
      got <- real_read_back(path, n)
      if (read_calls == 1L) {
        got[seq_len(min(2097152, length(got)))] <- as.raw(0)
      }
      got
    }
  )
  testthat::local_mocked_bindings(
    writeBin = function(object, con, size = NA_integer_,
                        endian = .Platform$endian, useBytes = FALSE) {
      write_cons[[length(write_cons) + 1L]] <<- con
      real_write_bin(object, con, size, endian, useBytes)
    },
    .package = "base"
  )

  .batch_qs2_save_verified(x, path, "test:")
  # Copy the record before any expectation runs: a failure report from
  # testthat calls writeBin() too, and the mock would record that call.
  cons <- write_cons

  expect_identical(read_calls, 2L)
  expect_length(cons, 2L)
  # Every write goes to the same path.
  expect_identical(cons, list(path, path))
  expect_identical(qs2::qs_read(path), x)
})

test_that("a persistent mismatch errors after 3 writes and keeps the destination", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "x.qs2")
  qs2::qs_save(list(old = TRUE), path)

  real_read_back <- .batch_read_back
  read_calls <- 0L
  testthat::local_mocked_bindings(
    .batch_read_back = function(path, n) {
      read_calls <<- read_calls + 1L
      got <- real_read_back(path, n)
      got[] <- as.raw(0)
      got
    }
  )

  msg <- tryCatch(
    {
      write_qs2_atomically(list(new = TRUE), path)
      NA_character_
    },
    error = function(e) conditionMessage(e)
  )

  expect_match(msg, "write_qs2_atomically\\(\\)")
  # The error names the temp, `<path>.tmp<random>`, which contains `path`.
  expect_true(grepl(path, msg, fixed = TRUE))
  expect_match(msg, "3 writes", fixed = TRUE)
  expect_identical(read_calls, 3L)
  expect_identical(qs2::qs_read(path), list(old = TRUE))
  expect_identical(list.files(dir, all.files = TRUE, no.. = TRUE), "x.qs2")
})

test_that(".batch_read_back() reads through dd iflag=direct on Linux", {
  skip_if_not(Sys.info()[["sysname"]] == "Linux")
  skip_if(Sys.which("dd") == "")
  dir <- withr::local_tempdir()
  path <- file.path(dir, "x.bin")
  writeBin(as.raw(seq_len(255)), path)
  expected <- readBin(path, "raw", 1000)

  real_pipe <- base::pipe
  real_read_bin <- base::readBin
  cmds <- character()
  fallback_calls <- 0L
  testthat::local_mocked_bindings(
    pipe = function(description, open = "", encoding = getOption("encoding")) {
      cmds[length(cmds) + 1L] <<- description
      real_pipe(description, open, encoding)
    },
    .package = "base"
  )
  testthat::local_mocked_bindings(
    readBin = function(con, what, n = 1L, size = NA_integer_, signed = TRUE,
                       endian = .Platform$endian) {
      # The dd branch reads the pipe connection with readBin() too. Only a
      # call on a file name is the fallback.
      if (is.character(con)) {
        fallback_calls <<- fallback_calls + 1L
      }
      real_read_bin(con, what, n, size, signed, endian)
    },
    .package = "base"
  )

  got <- .batch_read_back(path, 1000)

  expect_identical(got, expected)
  expect_length(cmds, 1L)
  expect_match(cmds, "iflag=direct", fixed = TRUE)
  expect_identical(fallback_calls, 0L)
})

test_that(".batch_read_back() falls back to readBin() silently", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "x.bin")
  writeBin(as.raw(seq_len(255)), path)
  expected <- readBin(path, "raw", 1000)

  # No dd on the PATH.
  local({
    real_sys_which <- base::Sys.which
    testthat::local_mocked_bindings(
      Sys.which = function(names) {
        out <- real_sys_which(names)
        out[names == "dd"] <- ""
        out
      },
      .package = "base"
    )
    expect_silent(got <- .batch_read_back(path, 1000))
    expect_identical(got, expected)
  })

  # dd exits non-zero.
  skip_if_not(Sys.info()[["sysname"]] == "Linux")
  skip_if(Sys.which("dd") == "")
  real_pipe <- base::pipe
  testthat::local_mocked_bindings(
    pipe = function(description, open = "", encoding = getOption("encoding")) {
      real_pipe(
        "dd if=/nonexistent iflag=direct status=none 2>/dev/null",
        open,
        encoding
      )
    },
    .package = "base"
  )
  expect_silent(got <- .batch_read_back(path, 1000))
  expect_identical(got, expected)
})
