# slurm_write(): the description becomes executable shell
#
# Everything above validates. This part writes. It produces one bash file for
# each job, plus `submit.sh`, and it submits nothing.
#
# The split between the two kinds of file is the invariant. A job file runs
# under Slurm and knows nothing about the chain. `submit.sh` holds the chain,
# and it is the only generated file that names the submission command. So a
# reader who wants to know what reaches the scheduler reads one file.
#
# Four items reach every job file, and no argument controls them. The output
# and error paths. A start timestamp. Peak memory. An end timestamp with the
# exit code, from an EXIT trap.
#
# The trap captures `$?` in its first statement. A statement before that one
# overwrites the status the body exited with, and the job then reports the
# status of the trap's own housekeeping instead.

# The driver's own name. A job may not take it. Both files land in one
# directory as `<name>.sh`, so the job would overwrite the driver.
.SLURM_WRITE_DRIVER_NAME <- "submit"

# The name of the file `slurm_write()` writes the driver into.
#
# `.SLURM_SUBMIT_DRIVER_FILE` lives here, not in R/slurm_submit.R. R sources
# package files in alphabetical order, and this line runs at source time. It
# MUST stay in the same file as `.SLURM_WRITE_DRIVER_NAME`, below it.
.SLURM_SUBMIT_DRIVER_FILE <- paste0(.SLURM_WRITE_DRIVER_NAME, ".sh")

#' Name the `Rscript` the version gate runs, and the body after it.
#'
#' `R.home("bin")` names the R that writes the chain. A bare `Rscript` names
#' whichever one comes first on the node's `PATH`.
#'
#' The job puts the directory of this path first on `PATH` before the body
#' runs. So a bare `Rscript` in the body is the binary the gate checked.
#'
#' `R CMD check` makes that difference visible. `tools:::add_dummies()` puts a
#' directory first on `PATH`. The directory holds an `Rscript` that prints a
#' complaint and exits 1. That enforces Writing R Extensions section 1.6.
#'
#' The option `batchit.rscript_path` overrides the default. Set it where the
#' compute node keeps R somewhere other than the machine that writes the chain.
#'
#' @return Character(1). An absolute path.
#' @noRd
.slurm_write_rscript_path <- function() {
  path <- getOption(
    "batchit.rscript_path",
    file.path(R.home("bin"), "Rscript")
  )
  .slurm_write_assert_string(path, "batchit.rscript_path")
  .slurm_it_assert_one_line(path, "batchit.rscript_path")
  return(path)
}

# --- validation helpers ------------------------------------------------------

#' Stop with the house prefix.
#' @param ... Message parts, pasted with no separator.
#' @return Never returns.
#' @noRd
.slurm_write_stop <- function(...) {
  stop("slurm_write(): ", ..., call. = FALSE)
}

#' Stop unless a value is one string that carries a character.
#' @param x The value.
#' @param field Character(1), the field name the message reports.
#' @return `invisible(x)`.
#' @noRd
.slurm_write_assert_string <- function(x, field) {
  ok <- is.character(x) && length(x) == 1L && !is.na(x)
  if (!ok) {
    .slurm_write_stop(
      "`",
      field,
      "` MUST be one non-NA string. Got: ",
      .slurm_it_show(x)
    )
  }
  if (!grepl("[^[:space:]]", x)) {
    .slurm_write_stop(
      "`",
      field,
      "` MUST hold at least one character that is not whitespace."
    )
  }
  return(invisible(x))
}

#' Stop when a directory path would break a `#SBATCH` directive.
#'
#' The path reaches `#SBATCH --output=` and `#SBATCH --error=`. A directive
#' ends at the first whitespace character, so Slurm reads the rest as a
#' separate token and the job writes its log somewhere else.
#'
#' @param x Character(1).
#' @param what Character(1), how the message names the path.
#' @return `invisible(x)`.
#' @noRd
.slurm_write_assert_no_whitespace <- function(x, what) {
  if (grepl("[[:space:]]", x)) {
    .slurm_write_stop(
      what,
      " holds a whitespace character, and it MUST hold none: ",
      .slurm_it_show(x),
      ". It reaches `#SBATCH --output=`, and a directive ends at the first ",
      "whitespace character."
    )
  }
  return(invisible(x))
}

#' Normalise the first argument to a list of jobs, and check the set.
#'
#' A single object is a chain of one. The two checks here are about the set of
#' jobs. `slurm_it()` sees one job, so it can make neither. A name is a file
#' name, and two jobs under one name write one file.
#'
#' @param x One `slurm_it` object, or a list of them.
#' @return A list of `slurm_it` objects.
#' @noRd
.slurm_write_jobs <- function(x) {
  jobs <- if (inherits(x, "slurm_it")) list(x) else x
  if (!is.list(jobs) || length(jobs) == 0L) {
    .slurm_write_stop(
      "`x` MUST be one slurm_it object, or a list of them. A chain holds at ",
      "least one job. Got: ",
      paste(class(x), collapse = "/"),
      "[",
      length(x),
      "]"
    )
  }
  for (i in seq_along(jobs)) {
    if (!inherits(jobs[[i]], "slurm_it")) {
      .slurm_write_stop(
        "`x[[",
        i,
        "]]` MUST be a slurm_it object. Got: ",
        paste(class(jobs[[i]]), collapse = "/")
      )
    }
  }
  used <- vapply(jobs, function(job) job[["name"]], character(1))
  if (anyDuplicated(used) > 0L) {
    .slurm_write_stop(
      "every job MUST take its own `name`, because the name is the file ",
      "name. Two jobs under one name write one file. Repeated: ",
      .slurm_it_show(unique(used[duplicated(used)]))
    )
  }
  if (.SLURM_WRITE_DRIVER_NAME %in% used) {
    .slurm_write_stop(
      "a job MUST NOT take the name `",
      .SLURM_WRITE_DRIVER_NAME,
      "`. The driver writes `",
      .SLURM_WRITE_DRIVER_NAME,
      ".sh` in the same directory, and the job would overwrite it."
    )
  }
  return(jobs)
}

# --- the generated text ------------------------------------------------------

#' Build the version gate for one job.
#'
#' The gate runs before the job body, so a refusal stops the job with nothing
#' done. A job that ran under the wrong package version costs more than a job
#' that did not run: its output looks complete.
#'
#' The gate prints the version it read, as `batchit: <package> <version>`. A
#' gate that only refuses leaves the accepted version out of the job log, so
#' the log cannot say which version the work ran under.
#'
#' Each package name and each version reaches a single-quoted shell word.
#' `slurm_it()` accepts letters, digits, periods and hyphens in these two
#' fields and nothing else, so neither can close that quote.
#'
#' The gate runs the interpreter under `env -u R_TESTS`. R reads `R_TESTS` at
#' startup and sources the name it holds. It resolves that name against the
#' subprocess's own working directory, which is rarely the directory holding
#' the file. The subprocess then dies before it reports a version.
#'
#' @param require_r_package Named character vector of package versions.
#' @return Character vector of shell lines. Empty when the job names no
#'   package.
#' @noRd
.slurm_write_version_gate_lines <- function(require_r_package) {
  if (length(require_r_package) == 0L) {
    return(character(0))
  }
  rscript <- shQuote(.slurm_write_rscript_path(), type = "sh")
  lines <- c(
    "# The version gate. A refusal here stops the job before the body runs.",
    ""
  )
  for (i in seq_along(require_r_package)) {
    pkg <- names(require_r_package)[i]
    ver <- require_r_package[[i]]
    lines <- c(
      lines,
      paste0(
        "if ! env -u R_TESTS ",
        rscript,
        " -e 'v <- utils::packageVersion(\"",
        pkg,
        "\"); cat(\"batchit: ",
        pkg,
        "\", as.character(v), \"\\n\"); stopifnot(v == package_version(\"",
        ver,
        "\"))'; then"
      ),
      paste0(
        "  printf 'batchit: R package ",
        pkg,
        " is not at version ",
        ver,
        ". Refusing to run the job body.\\n' >&2"
      ),
      "  exit 1",
      "fi",
      ""
    )
  }
  return(lines)
}

#' Build the line that puts the gate's R first on `PATH`.
#'
#' The gate names one interpreter by an absolute path. A bare `Rscript` in the
#' job body names whichever one comes first on the node's `PATH`. The two are
#' then different binaries, and the gate says nothing about the R that ran the
#' work.
#'
#' The line comes after the gate. So the gate still reads the `PATH` the job
#' started with, and a dummy `Rscript` first on that `PATH` cannot reach it.
#'
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_path_lines <- function() {
  bin <- dirname(.slurm_write_rscript_path())
  return(c(
    "# The body runs the R the gate checked, and not whichever Rscript the",
    "# node's PATH names first.",
    paste0("export PATH=", shQuote(bin, type = "sh"), ":\"$PATH\""),
    ""
  ))
}

#' Build the shell lines that record peak memory.
#'
#' The job reads the cgroup v2 counter of its own cgroup. It derives that path
#' at run time from `/proc/self/cgroup`, because the root counter
#' `/sys/fs/cgroup/memory.peak` is not readable inside a Slurm job.
#'
#' A job that cannot read a counter prints `batchit_peak_memory_unavailable`
#' and reports no number. There is no fallback to `VmHWM`, which measures the
#' job's own shell. A job that runs its work in a child process then reports a
#' few thousand kilobytes for work that held gigabytes. That wrong number
#' prints under the same heading a right one uses.
#'
#' `awk` exits 2 when `/proc/self/cgroup` is absent. The job runs under
#' `set -e`, so `|| true` is what stops that from killing the job before its
#' body runs.
#'
#' @param memory_peak_path Character(1), an explicit counter from the option
#'   `batchit.memory_peak_path`, or NULL to derive the path.
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_memory_peak_lines <- function(memory_peak_path) {
  if (is.null(memory_peak_path)) {
    assign_path <- c(
      "# The counter of this job's own cgroup. The root counter",
      "# /sys/fs/cgroup/memory.peak is not readable inside a Slurm job.",
      paste0(
        "batchit_cgroup=$(awk -F: '$1 == \"0\" { print $3 }' ",
        "/proc/self/cgroup 2>/dev/null || true)"
      ),
      "if [ -n \"$batchit_cgroup\" ]; then",
      "  batchit_memory_peak_path=\"/sys/fs/cgroup${batchit_cgroup}/memory.peak\"",
      "else",
      "  batchit_memory_peak_path=\"\"",
      "fi"
    )
  } else {
    assign_path <- paste0(
      "batchit_memory_peak_path=",
      shQuote(memory_peak_path, type = "sh")
    )
  }
  return(c(
    assign_path,
    "",
    "# Every number this job prints passes this test first. A read that fails",
    "# or gives anything else prints the unavailable marker instead.",
    "batchit_is_count() {",
    "  case $1 in",
    "    '' | *[!0-9]*) return 1 ;;",
    "    *) return 0 ;;",
    "  esac",
    "}",
    "",
    "batchit_record_peak_memory() {",
    "  batchit_value=\"\"",
    "  if [ -r \"$batchit_memory_peak_path\" ]; then",
    "    batchit_value=$(cat -- \"$batchit_memory_peak_path\" 2>/dev/null)",
    "  fi",
    "  if batchit_is_count \"$batchit_value\"; then",
    "    printf 'batchit_memory_peak_bytes %s\\n' \"$batchit_value\"",
    "  else",
    "    printf 'batchit_peak_memory_unavailable\\n'",
    "  fi",
    "}",
    "",
    .slurm_write_limit_cgroup_lines(),
    "",
    .slurm_write_unreclaimable_lines()
  ))
}

#' Build the shell lines that find the limit cgroup and report on it.
#'
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_limit_cgroup_lines <- function() {
  # The walk runs once, before the body. The exit trap reads memory.max and
  # memory.events of the cgroup that walk chose, and does not walk again.
  #
  # Every command that can fail before the body carries `|| ...` or sits in
  # an `if` condition. The job runs under `set -e`, and a missing or
  # unreadable file MUST NOT kill it.
  #
  # The oom_kill delta must itself pass batchit_is_count, so a negative delta
  # prints the marker. A negative delta has no meaning for a kill count.
  return(c(
    "# The limit cgroup: the cgroup whose memory.max the kernel enforces. A",
    "# Slurm job script runs in a cgroup with no limit of its own, so the walk",
    "# starts at the directory of the peak counter and goes up while the",
    "# directory holds a readable memory.max. The smallest numeric memory.max",
    "# wins. On a tie the outermost wins, because it charges everything the",
    "# killer charges. With no numeric limit, the starting directory wins. A",
    "# starting directory with no readable memory.events gives no limit cgroup.",
    "batchit_find_limit_cgroup() {",
    "  batchit_limit_cgroup=\"\"",
    "  if [ -z \"$batchit_memory_peak_path\" ]; then",
    "    return 0",
    "  fi",
    "  batchit_dir=$(dirname -- \"$batchit_memory_peak_path\")",
    "  if [ ! -r \"$batchit_dir/memory.events\" ]; then",
    "    return 0",
    "  fi",
    "  batchit_best=\"$batchit_dir\"",
    "  batchit_best_max=\"\"",
    "  while [ -r \"$batchit_dir/memory.max\" ]; do",
    "    batchit_value=$(cat -- \"$batchit_dir/memory.max\" 2>/dev/null) ||",
    "      batchit_value=\"\"",
    "    # -le, not -lt: the walk goes outwards, so a tie moves to the outer one.",
    "    if batchit_is_count \"$batchit_value\" &&",
    "      { [ -z \"$batchit_best_max\" ] ||",
    "        [ \"$batchit_value\" -le \"$batchit_best_max\" ]; }; then",
    "      batchit_best=\"$batchit_dir\"",
    "      batchit_best_max=\"$batchit_value\"",
    "    fi",
    "    batchit_parent=$(dirname -- \"$batchit_dir\")",
    "    if [ \"$batchit_parent\" = \"$batchit_dir\" ]; then",
    "      break",
    "    fi",
    "    batchit_dir=\"$batchit_parent\"",
    "  done",
    "  batchit_limit_cgroup=\"$batchit_best\"",
    "}",
    "",
    "batchit_read_oom_kill() {",
    "  awk '$1 == \"oom_kill\" { print $2 }' \\",
    "    \"$batchit_limit_cgroup/memory.events\" 2>/dev/null || true",
    "}",
    "",
    "batchit_record_memory_max() {",
    "  batchit_value=\"\"",
    "  if [ -n \"$batchit_limit_cgroup\" ] &&",
    "    [ -r \"$batchit_limit_cgroup/memory.max\" ]; then",
    "    batchit_value=$(cat -- \"$batchit_limit_cgroup/memory.max\" 2>/dev/null)",
    "  fi",
    "  if batchit_is_count \"$batchit_value\" || [ \"$batchit_value\" = max ]; then",
    "    printf 'batchit_memory_max_bytes %s\\n' \"$batchit_value\"",
    "  else",
    "    printf 'batchit_memory_max_unavailable\\n'",
    "  fi",
    "}",
    "",
    "# A delta, so that kills the cgroup recorded before the body are not",
    "# counted.",
    "batchit_record_oom_kill() {",
    "  batchit_value=\"\"",
    "  if [ -n \"$batchit_limit_cgroup\" ]; then",
    "    batchit_value=$(batchit_read_oom_kill)",
    "  fi",
    "  if batchit_is_count \"$batchit_oom_kill_start\" &&",
    "    batchit_is_count \"$batchit_value\"; then",
    "    batchit_value=$((10#$batchit_value - 10#$batchit_oom_kill_start))",
    "  else",
    "    batchit_value=\"\"",
    "  fi",
    "  if batchit_is_count \"$batchit_value\"; then",
    "    printf 'batchit_oom_kill %s\\n' \"$batchit_value\"",
    "  else",
    "    printf 'batchit_oom_kill_unavailable\\n'",
    "  fi",
    "}",
    "",
    "batchit_find_limit_cgroup",
    "batchit_oom_kill_start=\"\"",
    "if [ -n \"$batchit_limit_cgroup\" ]; then",
    "  batchit_oom_kill_start=$(batchit_read_oom_kill)",
    "fi"
  ))
}

#' Build the shell lines that sample the unreclaimable bytes of the limit
#' cgroup.
#'
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_unreclaimable_lines <- function() {
  # Three sources give the peak: one sample in the foreground before the body,
  # one sample every 10 s from a background loop, and one sample in the exit
  # trap. The loop runs in a subshell, so it keeps its own maximum in a
  # temporary file, and the trap reads that file.
  #
  # The peak prints only when the first sample, the temporary file and the
  # final sample are all valid. A loop sample that fails is skipped, and a job
  # shorter than 10 s has no loop sample at all.
  #
  # The job disowns the loop. A bare `wait` in the body then does not wait
  # for a loop that never ends. A disowned process is not a child that `wait`
  # accepts (bash prints "is not a child of this shell"), so the trap polls
  # `kill -0` instead.
  #
  # The trap stops the loop in four steps, so that no sampler process
  # outlives the job:
  # 1. SIGSTOP the loop. The kernel refuses a fork while a signal is pending,
  #    so from here the loop cannot start a new child.
  # 2. SIGKILL the children of the loop, by parent pid, not by pattern. A
  #    kill of the loop alone leaves its `sleep` running.
  # 3. SIGKILL the loop.
  # 4. Poll `kill -0` until the loop is gone.
  # A sample reads its files with the `read` builtin, so the only children
  # the loop ever has are `sleep` and `mv`. They start no process of their
  # own, so step 2 reaches every process the loop started.
  #
  # The loop can die at any point, so it writes its maximum to a second
  # path and renames that over the file the trap reads. A rename is atomic,
  # so the trap reads the old value or the new one, never a torn file. The
  # trap removes both paths.
  return(c(
    "# Unreclaimable bytes of the limit cgroup: memory.current less the file",
    "# pages that are not shmem, less the reclaimable slab, clamped at 0.",
    "batchit_unreclaimable_sample_seconds=10",
    "batchit_unreclaimable_first=\"\"",
    "batchit_unreclaimable_file=\"\"",
    "batchit_unreclaimable_pid=\"\"",
    "",
    "# Sets batchit_file, batchit_shmem and batchit_slab from memory.stat,",
    "# with builtins only, so a sample starts no process.",
    "batchit_read_stats() {",
    "  batchit_file=\"\"",
    "  batchit_shmem=\"\"",
    "  batchit_slab=\"\"",
    "  {",
    "    while read -r batchit_key batchit_rest; do",
    "      case $batchit_key in",
    "        file) batchit_file=\"$batchit_rest\" ;;",
    "        shmem) batchit_shmem=\"$batchit_rest\" ;;",
    "        slab_reclaimable) batchit_slab=\"$batchit_rest\" ;;",
    "      esac",
    "    done <\"$batchit_limit_cgroup/memory.stat\"",
    "  } 2>/dev/null || true",
    "}",
    "",
    "# Sets batchit_sample to the bytes now, or to \"\" when a read fails.",
    "batchit_sample_unreclaimable() {",
    "  batchit_sample=\"\"",
    "  if [ -z \"$batchit_limit_cgroup\" ]; then",
    "    return 0",
    "  fi",
    "  batchit_current=\"\"",
    "  {",
    "    read -r batchit_current <\"$batchit_limit_cgroup/memory.current\"",
    "  } 2>/dev/null || true",
    "  batchit_read_stats",
    "  if batchit_is_count \"$batchit_current\" &&",
    "    batchit_is_count \"$batchit_file\" &&",
    "    batchit_is_count \"$batchit_shmem\" &&",
    "    batchit_is_count \"$batchit_slab\"; then",
    "    batchit_sample=$((10#$batchit_current -",
    "      (10#$batchit_file - 10#$batchit_shmem) - 10#$batchit_slab))",
    "    if [ \"$batchit_sample\" -lt 0 ]; then",
    "      batchit_sample=0",
    "    fi",
    "  fi",
    "}",
    "",
    "# Runs in a subshell, with errexit off.",
    "batchit_unreclaimable_loop() {",
    "  set +e",
    "  batchit_loop_peak=\"\"",
    "  while :; do",
    "    sleep \"$batchit_unreclaimable_sample_seconds\"",
    "    batchit_sample_unreclaimable",
    "    if batchit_is_count \"$batchit_sample\" &&",
    "      { [ -z \"$batchit_loop_peak\" ] ||",
    "        [ \"$batchit_sample\" -gt \"$batchit_loop_peak\" ]; }; then",
    "      batchit_loop_peak=\"$batchit_sample\"",
    "      printf '%s\\n' \"$batchit_loop_peak\" \\",
    "        >\"$batchit_unreclaimable_file.next\" &&",
    "        mv -f -- \"$batchit_unreclaimable_file.next\" \\",
    "          \"$batchit_unreclaimable_file\"",
    "    fi",
    "  done",
    "}",
    "",
    "batchit_start_unreclaimable_sampler() {",
    "  batchit_sample_unreclaimable",
    "  batchit_unreclaimable_first=\"$batchit_sample\"",
    "  if ! batchit_is_count \"$batchit_unreclaimable_first\"; then",
    "    return 0",
    "  fi",
    "  batchit_unreclaimable_file=$(mktemp 2>/dev/null) ||",
    "    batchit_unreclaimable_file=\"\"",
    "  if [ -z \"$batchit_unreclaimable_file\" ]; then",
    "    return 0",
    "  fi",
    "  (batchit_unreclaimable_loop) </dev/null >/dev/null 2>&1 &",
    "  batchit_unreclaimable_pid=$!",
    "  disown \"$batchit_unreclaimable_pid\" 2>/dev/null || true",
    "}",
    "",
    "# SIGKILLs every process whose parent pid is $1. Without pkill (procps),",
    "# it reads the parent pid from /proc/<pid>/stat.",
    "batchit_kill_children() {",
    "  if command -v pkill >/dev/null 2>&1; then",
    "    pkill -KILL -P \"$1\" >/dev/null 2>&1",
    "    return 0",
    "  fi",
    "  for batchit_proc in /proc/[0-9]*/stat; do",
    "    {",
    "      read -r batchit_cpid batchit_comm batchit_state batchit_ppid \\",
    "        batchit_rest <\"$batchit_proc\"",
    "    } 2>/dev/null || continue",
    "    if [ \"$batchit_ppid\" = \"$1\" ]; then",
    "      kill -KILL \"$batchit_cpid\" >/dev/null 2>&1",
    "    fi",
    "  done",
    "}",
    "",
    "# Runs in the exit trap, after set +e.",
    "batchit_stop_unreclaimable_sampler() {",
    "  if [ -z \"$batchit_unreclaimable_pid\" ]; then",
    "    return 0",
    "  fi",
    "  kill -STOP \"$batchit_unreclaimable_pid\" >/dev/null 2>&1",
    "  batchit_kill_children \"$batchit_unreclaimable_pid\"",
    "  kill -KILL \"$batchit_unreclaimable_pid\" >/dev/null 2>&1",
    "  # SIGKILL cannot be caught, so this ends. The bound only keeps a kernel",
    "  # fault from hanging the job for ever.",
    "  batchit_polls=0",
    "  while kill -0 \"$batchit_unreclaimable_pid\" 2>/dev/null &&",
    "    [ \"$batchit_polls\" -lt 100 ]; do",
    "    sleep 0.1",
    "    batchit_polls=$((batchit_polls + 1))",
    "  done",
    "  batchit_unreclaimable_pid=\"\"",
    "}",
    "",
    "batchit_record_unreclaimable_peak() {",
    "  batchit_stop_unreclaimable_sampler",
    "  batchit_sample_unreclaimable",
    "  batchit_value=\"\"",
    "  if batchit_is_count \"$batchit_unreclaimable_first\" &&",
    "    [ -n \"$batchit_unreclaimable_file\" ] &&",
    "    batchit_is_count \"$batchit_sample\"; then",
    "    batchit_value=\"$batchit_unreclaimable_first\"",
    "    if [ \"$batchit_sample\" -gt \"$batchit_value\" ]; then",
    "      batchit_value=\"$batchit_sample\"",
    "    fi",
    "    batchit_loop_value=$(cat -- \"$batchit_unreclaimable_file\" 2>/dev/null)",
    "    if batchit_is_count \"$batchit_loop_value\" &&",
    "      [ \"$batchit_loop_value\" -gt \"$batchit_value\" ]; then",
    "      batchit_value=\"$batchit_loop_value\"",
    "    fi",
    "  fi",
    "  if [ -n \"$batchit_unreclaimable_file\" ]; then",
    "    rm -f -- \"$batchit_unreclaimable_file\" \\",
    "      \"$batchit_unreclaimable_file.next\"",
    "  fi",
    "  if batchit_is_count \"$batchit_value\"; then",
    "    printf 'batchit_unreclaimable_peak_bytes %s\\n' \"$batchit_value\"",
    "    printf 'batchit_unreclaimable_sample_seconds %s\\n' \\",
    "      \"$batchit_unreclaimable_sample_seconds\"",
    "  else",
    "    printf 'batchit_unreclaimable_peak_unavailable\\n'",
    "  fi",
    "}"
  ))
}

#' Build the text of one job file.
#'
#' `exclusive = FALSE` emits no line at all, which is the whole of the false
#' case. Slurm has no negative form of that option, so the absence of the
#' directive is what asks for a shared node.
#'
#' @param job One `slurm_it` object.
#' @param dir Character(1), the absolute directory the chain writes into.
#' @param memory_peak_path Character(1) or NULL, as
#'   `.slurm_write_memory_peak_lines()` takes it.
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_job_text <- function(job, dir, memory_peak_path) {
  name <- job[["name"]]
  extra <- job[["sbatch"]]
  header <- c(
    "#!/bin/bash",
    paste0("#SBATCH --job-name=", name),
    paste0("#SBATCH --cpus-per-task=", job[["cpus"]]),
    paste0("#SBATCH --mem=", job[["mem"]]),
    paste0("#SBATCH --time=", job[["time"]]),
    paste0("#SBATCH --output=", dir, "/", name, "_%j.out"),
    paste0("#SBATCH --error=", dir, "/", name, "_%j.err"),
    if (job[["requeue"]]) "#SBATCH --requeue" else "#SBATCH --no-requeue",
    if (job[["exclusive"]]) "#SBATCH --exclusive" else character(0),
    if (length(extra) > 0L) {
      paste0("#SBATCH --", names(extra), "=", extra)
    } else {
      character(0)
    }
  )
  preamble <- c(
    "",
    "# Written by batchit::slurm_write(). An edit here is lost the next time",
    "# the chain is written.",
    "#",
    "# The body stops at its first failing command, which is what a chain",
    "# built on --dependency=afterok needs.",
    "set -euo pipefail",
    "",
    "printf 'batchit_start %s\\n' \"$(date -Iseconds)\"",
    "",
    .slurm_write_memory_peak_lines(memory_peak_path),
    "",
    "batchit_on_exit() {",
    "  batchit_status=$?",
    "  set +e",
    "  printf 'batchit_end %s\\n' \"$(date -Iseconds)\"",
    "  batchit_record_peak_memory",
    "  batchit_record_memory_max",
    "  batchit_record_unreclaimable_peak",
    "  batchit_record_oom_kill",
    "  printf 'batchit_exit_code %s\\n' \"$batchit_status\"",
    "  exit \"$batchit_status\"",
    "}",
    "trap batchit_on_exit EXIT",
    "batchit_start_unreclaimable_sampler",
    ""
  )
  gate <- .slurm_write_version_gate_lines(job[["require_r_package"]])
  body <- c(
    "# The job body, as the caller wrote it.",
    strsplit(job[["script"]], "\n", fixed = TRUE)[[1]],
    ""
  )
  return(c(header, preamble, gate, .slurm_write_path_lines(), body))
}

#' Build the chain tokens for one position in the chain.
#'
#' Position 1 waits for nothing. Every later job waits for the one before it
#' to succeed. `--kill-on-invalid-dep=yes` is what removes a job whose
#' dependency failed, rather than leaving it queued forever.
#'
#' @param i Integer(1), the position in the chain.
#' @return Character vector of `sbatch` tokens. Empty at position 1.
#' @noRd
.slurm_write_dependency_tokens <- function(i) {
  if (i <= 1L) {
    return(character(0))
  }
  return(c(
    paste0("--dependency=afterok:\"$batchit_jid_", i - 1L, "\""),
    "--kill-on-invalid-dep=yes"
  ))
}

#' Build the text of the driver.
#'
#' The driver carries the preflight, then one `sbatch` call for each job.
#'
#' `--parsable` prints the job id alone on most clusters. On a federated
#' cluster it prints `jobid;cluster`, and the whole of that string reaching
#' `afterok:` is a dependency Slurm never satisfies. `cut -d';' -f1` takes the
#' id on both.
#'
#' @param jobs List of `slurm_it` objects, in chain order.
#' @param dir Character(1), the absolute directory the chain writes into.
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_driver_text <- function(jobs, dir) {
  lines <- c(
    "#!/bin/bash",
    "#",
    "# Written by batchit::slurm_write(). An edit here is lost the next time",
    "# the chain is written.",
    "#",
    "# This is the only generated file that names the submission command.",
    "set -euo pipefail",
    "",
    paste0("batchit_dir=", shQuote(dir, type = "sh")),
    "",
    .slurm_write_preflight_lines(jobs)
  )
  for (i in seq_along(jobs)) {
    name <- jobs[[i]][["name"]]
    tokens <- c("--parsable", .slurm_write_dependency_tokens(i))
    lines <- c(
      lines,
      paste0(
        "batchit_jid_",
        i,
        "=\"$(sbatch ",
        paste(tokens, collapse = " "),
        " \"$batchit_dir/",
        name,
        ".sh\" | cut -d';' -f1)\""
      ),
      paste0(
        "printf 'batchit_submitted %s %s\\n' '",
        name,
        "' \"$batchit_jid_",
        i,
        "\""
      ),
      ""
    )
  }
  return(lines)
}

# --- the writer --------------------------------------------------------------

#' Write a Slurm job chain
#'
#' Writes one bash file for each job, plus `submit.sh`. It submits nothing.
#'
#' `slurm_write()` owns `dir`. It deletes every `*.sh` file there before it
#' writes. The caller regenerates the chain on every run. So a chain of four
#' written over a chain of five MUST NOT leave the fifth job file behind. The
#' new `submit.sh` does not name that file, and it still runs by hand.
#'
#' `submit.sh` is the only generated file that names the submission command.
#' A job file runs under Slurm and knows nothing about the chain.
#'
#' @section What every job file carries:
#' Four items reach every job file, and no argument controls them.
#'
#' 1. The output and error paths, under `dir`.
#' 2. A start timestamp, before the job body.
#' 3. The memory lines, printed on exit. The next section names them.
#' 4. An end timestamp and the exit code, from an `EXIT` trap.
#'
#' The trap captures the exit status in its first statement. So the job
#' reports the status its body exited with, and not the status of the trap's
#' own work.
#'
#' A job file runs under `set -euo pipefail`. The body stops at its first
#' failing command, which is what a chain built on `--dependency=afterok`
#' needs.
#'
#' @section The memory lines on exit:
#' The `EXIT` trap prints five lines in this order, after `batchit_end` and
#' before `batchit_exit_code`. A value it cannot read gives a marker instead.
#' The list of markers comes below.
#'
#' 1. `batchit_memory_peak_bytes`: `memory.peak` of the job shell's own
#'    cgroup, in bytes. It includes page cache, which the kernel frees on
#'    demand.
#' 2. `batchit_memory_max_bytes`: `memory.max` of the limit cgroup, in bytes.
#'    It is the literal `max` when no cgroup on the walk has a numeric limit.
#' 3. `batchit_unreclaimable_peak_bytes`: the largest sample of the
#'    unreclaimable bytes of the limit cgroup.
#' 4. `batchit_unreclaimable_sample_seconds 10`: the interval between two
#'    samples, in seconds.
#' 5. `batchit_oom_kill`: the count of OOM kills in the subtree of the limit
#'    cgroup during the job.
#'
#' To find how close a job came to being killed, compare
#' `batchit_unreclaimable_peak_bytes` with `batchit_memory_max_bytes`, and
#' read `batchit_oom_kill`. Do not use `batchit_memory_peak_bytes` for this.
#' It reaches the limit on any job that reads enough data, with no kill. Jobs
#' 216 and 217 on a single-node Slurm cluster each reached their 95G limit and
#' had 0 OOM kills.
#'
#' The limit cgroup is the cgroup whose `memory.max` the kernel enforces. A
#' Slurm job shell runs in a cgroup with no limit of its own. So the job walks
#' up from the directory of the peak counter while a directory holds a
#' readable `memory.max`. The smallest numeric `memory.max` wins. On a tie the
#' outermost one wins, because it charges everything the OOM killer charges.
#' With no numeric limit on the walk, the limit cgroup is the starting
#' directory. A starting directory with no readable `memory.events` gives no
#' limit cgroup. The job finds the limit cgroup once, before the body.
#'
#' One unreclaimable sample is `memory.current - (file - shmem) -
#' slab_reclaimable` of the limit cgroup, clamped at 0. The fields `file`,
#' `shmem` and `slab_reclaimable` come from `memory.stat`. The job takes one
#' sample before the body, one every 10 s, and one in the exit trap. The
#' value is an approximation of what the OOM killer cannot free. It assumes
#' that swap is off. It ignores dirty and unevictable file pages, because it
#' counts every file page outside shmem as reclaimable. It can miss a spike
#' shorter than 10 s.
#'
#' A background loop takes the 10 s samples. The job disowns the loop, so a
#' bare `wait` in the job body still returns. The exit trap sends SIGSTOP to
#' the loop, then SIGKILL to the children of the loop, then SIGKILL to the
#' loop. So no sampler process outlives the exit trap.
#'
#' `batchit_oom_kill` is the `oom_kill` count in `memory.events` of the limit
#' cgroup at exit, less the count the job read before the body. So a kill
#' from before the job does not count. This line is the verdict of the OOM
#' killer itself.
#'
#' A value that cannot be read, or that is not a count, prints its marker and
#' no number. There are four markers:
#'
#' * `batchit_peak_memory_unavailable` replaces `batchit_memory_peak_bytes`.
#' * `batchit_memory_max_unavailable` replaces `batchit_memory_max_bytes`.
#' * `batchit_unreclaimable_peak_unavailable` replaces both unreclaimable
#'   lines.
#' * `batchit_oom_kill_unavailable` replaces `batchit_oom_kill`.
#'
#' With no limit cgroup, every line except `batchit_memory_peak_bytes` prints
#' its marker.
#' batchit reads no second counter. `VmHWM` from `/proc/self/status` measures
#' the job's own shell. It read 4,744 kB against a payload that held
#' 2,000,000,000 bytes in a child R process.
#'
#' The lines print only if the job shell lives to run its exit trap. If the
#' OOM killer kills the job shell itself, nothing prints. The Slurm job state
#' still records the kill.
#'
#' The option `batchit.memory_peak_path` names an explicit peak counter and
#' turns the derivation from `/proc/self/cgroup` off. Set it where the cluster
#' keeps the counter somewhere else. The walk to the limit cgroup then starts
#' from the directory of that counter. The root counter
#' `/sys/fs/cgroup/memory.peak` is not readable inside a Slurm job, so the
#' default reads the job shell's own cgroup.
#'
#' @section The version gate and its interpreter:
#' A job that names `require_r_package` carries a version gate before its body.
#' The gate MUST NOT depend on the environment that starts the job. So it runs
#' the interpreter under `env -u R_TESTS`. It also names that interpreter by an
#' absolute path.
#'
#' The path defaults to `file.path(R.home("bin"), "Rscript")`, which is the R
#' that writes the chain. Set the option `batchit.rscript_path` where the
#' compute node keeps R somewhere else. A bare `Rscript` would name whichever
#' one comes first on the node's `PATH`. A gate that cannot say which R it
#' asked proves nothing about a version.
#'
#' `R CMD check` exports `R_TESTS`, and every subprocess inherits it. So this
#' matters to a package that tests a generated job under `R CMD check`. A
#' production Slurm job carries no `R_TESTS`, so the unset costs nothing there.
#'
#' The gate prints the version it read, as `batchit: <package> <version>`. The
#' job log then names the version the work ran under, and not only the version
#' a refusal wanted.
#'
#' The job then puts the directory of that interpreter first on `PATH`, and it
#' does so after the gate. A bare `Rscript` in the body is therefore the
#' binary the gate checked. The gate itself still reads the `PATH` the job
#' started with, so a dummy `Rscript` first on that `PATH` cannot reach it.
#'
#' @section What `submit.sh` checks before it submits:
#' `submit.sh` runs two checks. A refusal writes `batchit: REFUSED:` to
#' standard error, exits 1, and submits nothing.
#'
#' 1. EVERY state `sinfo` reports for the node MUST be `idle`, `mixed` or
#'    `allocated`. The driver names the node with `hostname -s`. It deletes
#'    the trailing `*` that marks a node slurmctld cannot reach. It joins with
#'    commas the several lines that a node in more than one partition emits,
#'    then tests each one. A node drained in one partition and idle in another
#'    reports `drained,idle`, and it cannot run the job.
#' 2. A job name in the chain MUST NOT already appear in `squeue`. This check
#'    fails closed. A `squeue` that exits non-zero refuses the submission,
#'    because it leaves a duplicate possible.
#'
#' The node check reads the node the driver itself runs on. Run `submit.sh` on
#' a login node, and `hostname -s` names that login node.
#'
#' @section What the tests of `submit.sh` do not prove:
#' The tests drive the generated `submit.sh` with stub `hostname`, `sinfo`,
#' `squeue` and `sbatch` programs on `PATH`. So they prove the shell branching
#' against a protocol the tests wrote. Four things stay unproven.
#'
#' 1. The argument spelling that the real `sinfo` and `squeue` accept.
#' 2. The output grammar that the real `sinfo` and `squeue` produce.
#' 3. Which users' jobs `squeue` reports. The check reads every job the caller
#'    can see, and no option scopes it to one user.
#' 4. That two `submit.sh` runs started at the same time cannot both pass.
#'    Each one reads `squeue` before either one submits.
#'
#' @param x One `slurm_it` object, or a list of them. List position is chain
#'   order: job `i` waits for job `i - 1` to succeed. Every job MUST take its
#'   own `name`, and no job may take the name `submit`.
#' @param dir Character(1). The directory to write into. `slurm_write()`
#'   creates it when it is absent, and it owns every `*.sh` file in it. The
#'   path MUST hold no whitespace character, because it reaches
#'   `#SBATCH --output=`.
#' @return Character vector of the paths written, invisibly. The job paths
#'   come first, in chain order, and the `submit.sh` path comes last. Every
#'   path is mode 0755.
#' @family slurm
#' @seealso `vignette("batchit")`, section "Slurm: write a chain of
#'   jobs".
#' @examples
#' dir <- file.path(tempdir(), "batchit-chain")
#' jobs <- list(
#'   slurm_it(
#'     script = "Rscript s1_build.R",
#'     name = "proj_s1",
#'     cpus = 6,
#'     mem = "85G",
#'     time = "12:00:00"
#'   ),
#'   slurm_it(
#'     script = "Rscript s2_report.R",
#'     name = "proj_s2",
#'     cpus = 2,
#'     mem = "8G",
#'     time = "01:00:00"
#'   )
#' )
#' paths <- slurm_write(jobs, dir)
#' basename(paths)
#' unlink(dir, recursive = TRUE)
#' @export
slurm_write <- function(x, dir) {
  jobs <- .slurm_write_jobs(x)
  .slurm_write_assert_string(dir, "dir")
  .slurm_write_assert_no_whitespace(dir, "`dir`")
  memory_peak_path <- getOption("batchit.memory_peak_path")
  if (!is.null(memory_peak_path)) {
    .slurm_write_assert_string(memory_peak_path, "batchit.memory_peak_path")
  }

  if (!dir.exists(dir)) {
    made <- dir.create(dir, recursive = TRUE, showWarnings = FALSE)
    if (!made) {
      .slurm_write_stop("could not create `dir`: ", .slurm_it_show(dir))
    }
  }
  dir_abs <- normalizePath(dir, winslash = "/", mustWork = TRUE)
  .slurm_write_assert_no_whitespace(dir_abs, "the absolute path of `dir`")

  # slurm_write() owns dir. An orphaned job file from a longer previous chain
  # is unreferenced by the new submit.sh, and it still runs by hand.
  stale <- list.files(
    dir_abs,
    pattern = "\\.sh$",
    full.names = TRUE,
    all.files = TRUE
  )
  stale <- stale[!dir.exists(stale)]
  if (length(stale) > 0L) {
    gone <- file.remove(stale)
    if (!all(gone)) {
      .slurm_write_stop(
        "could not delete a stale script in `dir`: ",
        .slurm_it_show(stale[!gone])
      )
    }
  }

  job_paths <- character(length(jobs))
  for (i in seq_along(jobs)) {
    job_paths[[i]] <- file.path(dir_abs, paste0(jobs[[i]][["name"]], ".sh"))
    writeLines(
      .slurm_write_job_text(jobs[[i]], dir_abs, memory_peak_path),
      job_paths[[i]]
    )
  }
  driver_path <- file.path(
    dir_abs,
    paste0(.SLURM_WRITE_DRIVER_NAME, ".sh")
  )
  writeLines(.slurm_write_driver_text(jobs, dir_abs), driver_path)

  out <- c(job_paths, driver_path)
  Sys.chmod(out, "0755")
  return(invisible(out))
}

# --- the preflight the driver runs before its first sbatch --------------------
#
# Both checks are ported from the submit_tte.sh driver that ran the 2026 TTE
# pipeline. Each one has cost a real run, or would have.
#
# The node check reads THIS node. A check on "any node in any state" passes
# while the one node that matters is drained, which is the case it exists to
# catch.
#
# The duplicate check fails closed. Two chains on one directory overwrite each
# other's output. A `squeue` that cannot answer leaves that possibility open,
# so it is a reason to stop.

# The node states that can accept work. Any other state refuses.
#
# EVERY state the node reports must be in this set. A membership test on the
# comma-joined value would accept `drained,idle`, because `idle` is present.
# The node is drained in one partition, so it will not run the job, and the
# submission would wait PENDING until somebody noticed.
.SLURM_WRITE_NODE_STATES_OK <- c("idle", "mixed", "allocated")

#' Build the preflight the driver runs before its first `sbatch`.
#'
#' Four details of the generated shell are load-bearing, and each one has a
#' failure mode that reads as a pass.
#'
#' `tr -d '*'` deletes the suffix `sinfo` writes on a node that slurmctld
#' cannot reach. Without it, `idle*` never matches `idle` and a healthy node
#' refuses.
#'
#' `sort -u | paste -sd,` collapses the several lines a node in more than one
#' partition emits. Without `paste`, the value keeps its line breaks, no
#' branch matches, and a healthy node refuses.
#'
#' `IFS=, read -ra` then splits that value again, and the generated loop tests
#' each state on its own. `read -ra` performs no globbing and starts no
#' pipeline, so it needs neither `set -f` nor a guard against `SIGPIPE`.
#'
#' The duplicate test reads a bash here-string, and not `printf | grep -qxF`.
#' `grep -q` exits at the first match, which sends `SIGPIPE` to `printf`.
#' Under `set -o pipefail` the pipeline then reports 141, and the caller reads
#' that as "no duplicate". Measured on bash 5.3 with 200,000 lines: the
#' pipeline reports 141 and misses a match that is present. A here-string is
#' not a pipeline, so it cannot do this.
#'
#' `sinfo` exits 0 and prints nothing for a node name it does not know, so the
#' empty result needs its own branch. Verified against Slurm 25.11.2.
#'
#' No comment in the generated preflight writes the word `sbatch`. A test
#' counts the submission lines of `submit.sh` by matching that name, and a
#' comment that holds it counts as one more line.
#'
#' @param jobs List of `slurm_it` objects, in chain order.
#' @return Character vector of shell lines.
#' @noRd
.slurm_write_preflight_lines <- function(jobs) {
  names_sh <- vapply(
    jobs,
    function(job) shQuote(job[["name"]], type = "sh"),
    character(1)
  )
  states <- paste(.SLURM_WRITE_NODE_STATES_OK, collapse = " | ")
  return(c(
    "# --- preflight ---------------------------------------------------------",
    "# Both checks run before the first submission, so a refusal costs",
    "# seconds and leaves the queue as it was.",
    "",
    "batchit_refuse() {",
    "  printf 'batchit: REFUSED: %s\\n' \"$*\" >&2",
    "  exit 1",
    "}",
    "",
    "# 1. THIS node must be able to accept work. A check on any node in any",
    "#    state passes while the one node that matters is drained.",
    "if ! batchit_node=\"$(hostname -s)\"; then",
    paste0(
      "  batchit_refuse 'hostname -s failed, so the node this chain would ",
      "run on cannot be identified.'"
    ),
    "fi",
    paste0(
      "if ! batchit_state=\"$(sinfo -h -n \"$batchit_node\" -o '%T' ",
      "| tr -d '*' | sort -u | paste -sd,)\"; then"
    ),
    paste0(
      "  batchit_refuse \"sinfo failed for node $batchit_node. ",
      "Is slurmctld running?\""
    ),
    "fi",
    "if [ -z \"$batchit_state\" ]; then",
    paste0(
      "  batchit_refuse \"sinfo reported no state for node $batchit_node. ",
      "It exits 0 and prints nothing for a node it does not know, so check ",
      "NodeName in slurm.conf.\""
    ),
    "fi",
    "# EVERY state must be able to run work. A node drained in one partition",
    "# and idle in another arrives here as `drained,idle`. It will not run",
    "# the job, so the driver refuses.",
    "IFS=, read -ra batchit_states <<< \"$batchit_state\"",
    "for batchit_one in \"${batchit_states[@]}\"; do",
    "  case \"$batchit_one\" in",
    paste0("    ", states, ") : ;;"),
    "    *)",
    paste0(
      "      batchit_refuse \"node $batchit_node is in state ",
      "'$batchit_state' and will not run work. If it is drained, fix the ",
      "cause first, then: sudo scontrol update NodeName=$batchit_node ",
      "State=RESUME\""
    ),
    "      ;;",
    "  esac",
    "done",
    "",
    "# 2. Refuse a duplicate, and fail closed. A squeue that cannot answer",
    "#    leaves a second chain possible, so it is a reason to stop.",
    "if ! batchit_queued=\"$(squeue -h -o '%j')\"; then",
    paste0(
      "  batchit_refuse 'squeue failed, so a duplicate submission cannot be ",
      "ruled out.'"
    ),
    "fi",
    "# A here-string, and not printf | grep -q: grep -q exits at the first",
    "# match, printf takes SIGPIPE, and pipefail then reports 141 as no match.",
    paste0("for batchit_name in ", paste(names_sh, collapse = " "), "; do"),
    "  if grep -qxF -- \"$batchit_name\" <<< \"$batchit_queued\"; then",
    paste0(
      "    batchit_refuse \"a job named $batchit_name is already queued or ",
      "running.\""
    ),
    "  fi",
    "done",
    ""
  ))
}
