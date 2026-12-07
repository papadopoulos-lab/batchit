# slurm_write() turns a validated description into executable shell, so most of
# what matters here is behaviour rather than text. Three properties cannot be
# read off a generated file at all, and each one has its own block below:
#
#   * the exit code survives the EXIT trap,
#   * a version refusal stops the job body,
#   * the driver hands `afterok` the job id alone.
#
# `bash -n` proves syntax and nothing else. Its failure code is 2, not 1.

ok_job <- function(name, ...) {
  args <- list(
    script = "true",
    name = name,
    cpus = 2,
    mem = "1G",
    time = "01:00:00"
  )
  over <- list(...)
  for (nm in names(over)) {
    args[nm] <- list(over[[nm]])
  }
  do.call(batchit::slurm_it, args)
}

# Run a generated file and return its status with both streams.
#
# stdout and stderr go to separate files. Two redirections to one file each
# open it with truncation, and the two streams then overwrite each other.
run_bash <- function(path, tmp, tag) {
  skip_without_bash()
  out <- file.path(tmp, paste0(tag, ".out"))
  err <- file.path(tmp, paste0(tag, ".err"))
  status <- system2("bash", shQuote(path), stdout = out, stderr = err)
  list(
    status = status,
    out = readLines(out, warn = FALSE),
    err = readLines(err, warn = FALSE)
  )
}

# --- the API -----------------------------------------------------------------

test_that("slurm_write() takes two arguments", {
  # The peak-memory path is an option, not a third formal. A formal would put a
  # cluster-wide property on every call site.
  expect_identical(names(formals(batchit::slurm_write)), c("x", "dir"))
})

# --- what gets written -------------------------------------------------------

test_that("slurm_write() writes one file for each job, plus the driver", {
  tmp <- withr::local_tempdir()
  dir <- file.path(tmp, "chain")

  paths <- withVisible(batchit::slurm_write(
    list(ok_job("proj_s1"), ok_job("proj_s2")),
    dir
  ))
  expect_false(paths[["visible"]])
  out <- paths[["value"]]

  expect_length(out, 3L)
  expect_identical(basename(out), c("proj_s1.sh", "proj_s2.sh", "submit.sh"))
  expect_true(all(file.exists(out)))
  testthat::skip_if(
    .Platform$OS.type == "windows",
    "Windows has no POSIX execute bit, so Sys.chmod() cannot set mode 755"
  )
  expect_identical(
    unname(as.character(file.mode(out))),
    rep("755", 3L)
  )
})

test_that("slurm_write() accepts one bare slurm_it object", {
  tmp <- withr::local_tempdir()
  out <- batchit::slurm_write(ok_job("solo"), file.path(tmp, "chain"))

  expect_identical(basename(out), c("solo.sh", "submit.sh"))
})

test_that("slurm_write() owns dir and deletes the previous chain", {
  tmp <- withr::local_tempdir()
  dir <- file.path(tmp, "chain")

  five <- batchit::slurm_write(
    lapply(paste0("s", 1:5), ok_job),
    dir
  )
  four <- batchit::slurm_write(
    lapply(paste0("s", 1:4), ok_job),
    dir
  )

  # The orphaned fifth file is unreferenced by the new driver, and it still
  # runs by hand. That is the reason the directory is owned rather than added
  # to.
  expect_false(file.exists(five[[5]]))
  expect_setequal(
    list.files(dir, pattern = "\\.sh$"),
    c(paste0("s", 1:4, ".sh"), "submit.sh")
  )
  expect_true(all(file.exists(four)))
})

# --- the invariant -----------------------------------------------------------

test_that("no job file names the submission command", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1"), ok_job("proj_s2")),
    file.path(tmp, "chain")
  )
  jobs <- paths[1:2]
  driver <- paths[[3]]

  for (p in jobs) {
    lines <- readLines(p, warn = FALSE)
    expect_identical(
      sum(grepl("sbatch", lines, fixed = TRUE)),
      0L,
      info = basename(p)
    )
  }
  expect_gt(
    sum(grepl("sbatch", readLines(driver, warn = FALSE), fixed = TRUE)),
    0L
  )
})

test_that("every generated file is syntactically valid bash", {
  skip_without_bash()
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(
      ok_job("proj_s1", require_r_package = c(stats = "1.0")),
      ok_job("proj_s2", exclusive = TRUE, sbatch = c(partition = "core")),
      ok_job("proj_s3", requeue = FALSE, script = "echo one\necho two")
    ),
    file.path(tmp, "chain")
  )

  for (p in paths) {
    expect_identical(
      system2("bash", c("-n", shQuote(p))),
      0L,
      info = basename(p)
    )
  }
})

# --- the directives ----------------------------------------------------------

test_that("every job file carries the four automatic items", {
  tmp <- withr::local_tempdir()
  dir <- file.path(tmp, "chain")
  paths <- batchit::slurm_write(list(ok_job("proj_s1")), dir)
  lines <- readLines(paths[[1]], warn = FALSE)
  abs_dir <- dirname(paths[[1]])

  expect_true(
    paste0("#SBATCH --output=", abs_dir, "/proj_s1_%j.out") %in% lines
  )
  expect_true(paste0("#SBATCH --error=", abs_dir, "/proj_s1_%j.err") %in% lines)
  expect_true(any(grepl("^printf 'batchit_start ", lines)))
  expect_true(any(grepl("batchit_record_peak_memory", lines)))
  expect_true("trap batchit_on_exit EXIT" %in% lines)

  # The trap's first statement is what captures the status the body exited
  # with. A statement before it overwrites that status.
  trap_open <- which(lines == "batchit_on_exit() {")
  expect_length(trap_open, 1L)
  expect_identical(lines[[trap_open + 1L]], "  batchit_status=$?")
})

test_that("time is always set, and exclusive has an explicit false case", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(
      ok_job("shared"),
      ok_job("whole_node", exclusive = TRUE, requeue = FALSE)
    ),
    file.path(tmp, "chain")
  )
  shared <- readLines(paths[[1]], warn = FALSE)
  whole <- readLines(paths[[2]], warn = FALSE)

  expect_true("#SBATCH --time=01:00:00" %in% shared)
  expect_true("#SBATCH --time=01:00:00" %in% whole)

  # The false case is the absence of the directive, because Slurm has no
  # negative form of it. So no token of that name may appear anywhere.
  expect_identical(sum(grepl("exclusive", shared, fixed = TRUE)), 0L)
  expect_true("#SBATCH --exclusive" %in% whole)

  expect_true("#SBATCH --requeue" %in% shared)
  expect_true("#SBATCH --no-requeue" %in% whole)
})

test_that("an extra sbatch option reaches the job as a directive", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job(
      "proj_s1",
      sbatch = c(partition = "core", "mail-type" = "FAIL")
    )),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[1]], warn = FALSE)

  expect_true("#SBATCH --partition=core" %in% lines)
  expect_true("#SBATCH --mail-type=FAIL" %in% lines)
})

# --- the chain ---------------------------------------------------------------

test_that("the driver wires each job to the one before it with afterok", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1"), ok_job("proj_s2"), ok_job("proj_s3")),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[4]], warn = FALSE)
  submits <- grep("sbatch", lines, fixed = TRUE, value = TRUE)

  expect_length(submits, 3L)
  expect_false(grepl("--dependency", submits[[1]], fixed = TRUE))
  expect_true(grepl(
    "--dependency=afterok:\"$batchit_jid_1\"",
    submits[[2]],
    fixed = TRUE
  ))
  expect_true(grepl(
    "--dependency=afterok:\"$batchit_jid_2\"",
    submits[[3]],
    fixed = TRUE
  ))
  expect_true(all(grepl(
    "--kill-on-invalid-dep=yes",
    submits[2:3],
    fixed = TRUE
  )))
})

test_that("the driver hands afterok the job id alone", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1"), ok_job("proj_s2")),
    file.path(tmp, "chain")
  )

  # Stubs on PATH stand in for the scheduler. `sbatch` records its own
  # arguments and answers in the federated form, `jobid;cluster`. The whole
  # of that string reaching afterok: is a dependency Slurm never satisfies.
  #
  # The preflight runs before the first submission, so `hostname`, `sinfo`
  # and `squeue` are stubbed as well. `helper-slurm-stubs.R` says why a
  # driver block stubs every one of them.
  log <- file.path(tmp, "sbatch.log")
  stub_path <- slurm_stub_path(
    file.path(tmp, "bin"),
    list(
      hostname = slurm_stub_fixed("stub-node"),
      sinfo = slurm_stub_fixed("idle"),
      squeue = slurm_stub_fixed(""),
      sbatch = c(
        "printf '%s\\n' \"$*\" >> \"$SBATCH_LOG\"",
        "printf '%s;cluster1\\n' \"$(wc -l < \"$SBATCH_LOG\")\""
      )
    )
  )

  run <- withr::with_envvar(
    c(PATH = stub_path, SBATCH_LOG = log),
    run_bash(paths[[3]], tmp, "driver")
  )

  expect_identical(run[["status"]], 0L)
  argv <- readLines(log, warn = FALSE)
  expect_length(argv, 2L)
  expect_false(grepl("--dependency", argv[[1]], fixed = TRUE))
  expect_true(grepl("--dependency=afterok:1 ", argv[[2]], fixed = TRUE))
  expect_identical(sum(grepl("cluster1", argv, fixed = TRUE)), 0L)
  expect_true("batchit_submitted proj_s2 2" %in% run[["out"]])
})

test_that("slurm_stub_path() refuses a Slurm command the caller left unstubbed", {
  # The guard that keeps the block above hermetic. This block leaves `sinfo`
  # out, so the shim answers in place of the host and the driver refuses.
  #
  # Without the shim the host answers. A block that forgets a stub then
  # passes on a machine with Slurm installed, and fails on one without it.
  # That is the CI failure on 508315e, and this block makes it visible
  # on every machine.
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1")),
    file.path(tmp, "chain")
  )

  stub_path <- slurm_stub_path(
    file.path(tmp, "bin"),
    list(
      hostname = slurm_stub_fixed("stub-node"),
      squeue = slurm_stub_fixed(""),
      sbatch = slurm_stub_fixed("424242")
    )
  )
  run <- withr::with_envvar(
    c(PATH = stub_path),
    run_bash(paths[[2]], tmp, "unstubbed")
  )
  why <- paste(
    c("stderr:", run[["err"]], "stdout:", run[["out"]]),
    collapse = "\n"
  )

  expect_identical(run[["status"]], 1L, info = why)
  expect_match(
    paste(run[["err"]], collapse = "\n"),
    "batchit test guard: sinfo reached the host",
    fixed = TRUE
  )
  # It refused before it submitted.
  expect_identical(run[["out"]], character(0), info = why)
})

# --- behaviour that no amount of text parsing reaches -------------------------

test_that("the exit code survives the EXIT trap", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("dies", script = "exit 37")),
    file.path(tmp, "chain")
  )

  run <- run_bash(paths[[1]], tmp, "dies")

  expect_identical(run[["status"]], 37L)
  expect_true(any(grepl("^batchit_end ", run[["out"]])))
  expect_true("batchit_exit_code 37" %in% run[["out"]])
})

test_that("a require_r_package refusal stops the job body", {
  tmp <- withr::local_tempdir()
  marker <- file.path(tmp, "marker")
  paths <- batchit::slurm_write(
    list(ok_job(
      "gated",
      script = paste0("touch ", shQuote(marker)),
      require_r_package = c(stats = "0.1")
    )),
    file.path(tmp, "chain")
  )

  run <- run_bash(paths[[1]], tmp, "gated")

  # Printing a complaint and running the body anyway is the failure mode, so
  # the marker is the assertion, not the message.
  expect_false(file.exists(marker))
  expect_false(identical(run[["status"]], 0L))
  expect_true(any(grepl("is not at version 0.1", run[["err"]])))
})

test_that("a satisfied require_r_package lets the job body run", {
  tmp <- withr::local_tempdir()
  marker <- file.path(tmp, "marker")
  installed <- as.character(utils::packageVersion("stats"))
  paths <- batchit::slurm_write(
    list(ok_job(
      "gated",
      script = paste0("touch ", shQuote(marker)),
      require_r_package = stats::setNames(installed, "stats")
    )),
    file.path(tmp, "chain")
  )

  run <- run_bash(paths[[1]], tmp, "gated")

  expect_identical(run[["status"]], 0L)
  expect_true(file.exists(marker))
})

# --- the PATH the body runs under --------------------------------------------

test_that("the PATH export sits after the gate and before the body", {
  # Order is the whole of it. Before the gate, the export would put the gate's
  # own R first on PATH, and the gate would stop proving which R it asked.
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job(
      "gated",
      script = "echo body",
      require_r_package = c(stats = "1.0")
    )),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[1]], warn = FALSE)

  export <- grep("^export PATH=", lines)
  gate <- grep("packageVersion", lines)
  body <- which(lines == "echo body")

  expect_length(export, 1L)
  expect_length(gate, 1L)
  expect_length(body, 1L)
  expect_lt(gate, export)
  expect_lt(export, body)
  expect_identical(
    lines[[export]],
    paste0("export PATH=", shQuote(R.home("bin"), type = "sh"), ":\"$PATH\"")
  )
})

test_that("a job that names no package exports the PATH as well", {
  # The export is not the gate's. A body that calls R needs the same binary
  # whether or not the job pinned a version.
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(list(ok_job("plain")), file.path(tmp, "chain"))
  lines <- readLines(paths[[1]], warn = FALSE)

  expect_identical(sum(grepl("packageVersion", lines, fixed = TRUE)), 0L)
  expect_length(grep("^export PATH=", lines), 1L)
})

test_that("batchit.rscript_path decides the directory the job exports", {
  withr::local_options(batchit.rscript_path = "/opt/R/4.5.2/bin/Rscript")
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1")),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[1]], warn = FALSE)

  expect_true("export PATH='/opt/R/4.5.2/bin':\"$PATH\"" %in% lines)
  skip_without_bash()
  expect_identical(system2("bash", c("-n", shQuote(paths[[1]]))), 0L)
})

# --- peak memory, one branch at a time ---------------------------------------

test_that("a job that cannot read the counter reports no number", {
  tmp <- withr::local_tempdir()
  absent <- file.path(tmp, "absent-counter")
  expect_false(file.exists(absent))

  withr::local_options(batchit.memory_peak_path = absent)
  paths <- batchit::slurm_write(
    list(ok_job("unreadable")),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "unreadable")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_peak_memory_unavailable" %in% run[["out"]])
  expect_identical(
    sum(grepl("batchit_memory_peak_bytes", run[["out"]], fixed = TRUE)),
    0L
  )
})

test_that("a job that can read the counter reports its value", {
  tmp <- withr::local_tempdir()
  counter <- file.path(tmp, "memory.peak")
  writeLines("123456789", counter)

  withr::local_options(batchit.memory_peak_path = counter)
  paths <- batchit::slurm_write(
    list(ok_job("primary")),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[1]], warn = FALSE)
  run <- run_bash(paths[[1]], tmp, "primary")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_memory_peak_bytes 123456789" %in% run[["out"]])
  expect_true(
    paste0("batchit_memory_peak_path='", counter, "'") %in% lines
  )

  # The explicit counter replaces the derivation. A job that carried both
  # would read whichever line the shell assigned last.
  expect_false(any(grepl("/proc/self/cgroup", lines, fixed = TRUE)))
})

test_that("the default job derives the counter of its own cgroup", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(
    list(ok_job("proj_s1")),
    file.path(tmp, "chain")
  )
  lines <- readLines(paths[[1]], warn = FALSE)

  # The two branch tests above each set `batchit.memory_peak_path`, so this is
  # what ties the branches back to the path a real job reads. No option is set
  # here, so the job derives its own.
  expect_null(getOption("batchit.memory_peak_path"))
  expect_true(any(grepl(
    "batchit_cgroup=$(awk -F: '$1 == \"0\" { print $3 }' /proc/self/cgroup",
    lines,
    fixed = TRUE
  )))
  expect_true(
    "  batchit_memory_peak_path=\"/sys/fs/cgroup${batchit_cgroup}/memory.peak\"" %in%
      lines
  )

  # The root counter is not readable inside a Slurm job, measured on this
  # box: job 45 reported `root NOT READABLE`. A job that assigned it would
  # report the wrapper shell instead of the work.
  expect_false(
    "batchit_memory_peak_path='/sys/fs/cgroup/memory.peak'" %in% lines
  )
})

test_that("a job whose cgroup cannot be derived reports no number", {
  # `awk` exits 2 when /proc/self/cgroup is absent, and prints nothing when
  # the file carries no unified `0::` line. This stub is both cases at once.
  # The job runs under `set -e`, so it also proves the `|| true` keeps a
  # failing `awk` from killing the job before its body runs.
  tmp <- withr::local_tempdir()
  bin <- file.path(tmp, "bin")
  dir.create(bin)
  slurm_stub_write(bin, "awk", "exit 2")

  paths <- batchit::slurm_write(
    list(ok_job("nocgroup")),
    file.path(tmp, "chain")
  )
  withr::local_envvar(
    PATH = paste(bin, Sys.getenv("PATH"), sep = .Platform$path.sep)
  )
  run <- run_bash(paths[[1]], tmp, "nocgroup")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_peak_memory_unavailable" %in% run[["out"]])
  expect_identical(
    sum(grepl("batchit_memory_peak_bytes", run[["out"]], fixed = TRUE)),
    0L
  )
})

test_that("no generated file mentions VmHWM, under either emitted shape", {
  # `VmHWM` measures the shell that reads it. Job 46 on this box reported
  # `batchit_vmhwm_kb 4744` for a body that held 2,000,000,000 bytes in a
  # child R process. A wrong number prints under the same heading a right one
  # uses, so no job may fall back to it.
  tmp <- withr::local_tempdir()
  derived <- batchit::slurm_write(
    list(ok_job("proj_s1"), ok_job("proj_s2")),
    file.path(tmp, "derived")
  )
  withr::local_options(batchit.memory_peak_path = file.path(tmp, "counter"))
  explicit <- batchit::slurm_write(
    list(ok_job("proj_s1")),
    file.path(tmp, "explicit")
  )

  for (path in c(derived, explicit)) {
    expect_false(
      any(grepl("VmHWM", readLines(path, warn = FALSE), fixed = TRUE)),
      info = path
    )
  }
})

# --- the limit cgroup --------------------------------------------------------
#
# A fake tree in the shape job 217 measured: the job script's own cgroup
# (`task`) has memory.max `max`, and the limit sits on two ancestors at once.
# `cg` has no memory.max, as /sys/fs/cgroup has none, so the walk ends there.

events_lines <- function(oom_kill) {
  c(
    "low 0",
    "high 0",
    "max 0",
    "oom 0",
    paste("oom_kill", oom_kill),
    "oom_group_kill 0"
  )
}

limit_tree <- function(tmp, events = TRUE) {
  cg <- file.path(tmp, "cg")
  job <- file.path(cg, "job")
  user <- file.path(job, "user")
  task <- file.path(user, "task")
  dir.create(task, recursive = TRUE)
  writeLines("1000000", file.path(job, "memory.max"))
  writeLines("1000000", file.path(user, "memory.max"))
  writeLines("max", file.path(task, "memory.max"))
  writeLines("4096", file.path(task, "memory.peak"))
  if (events) {
    writeLines(events_lines(3), file.path(job, "memory.events"))
    writeLines(events_lines(3), file.path(user, "memory.events"))
    writeLines(events_lines(0), file.path(task, "memory.events"))
  }
  withr::local_options(
    batchit.memory_peak_path = file.path(task, "memory.peak"),
    .local_envir = parent.frame()
  )
  return(list(cg = cg, job = job, user = user, task = task))
}

# A body line that overwrites `path` with `lines`.
write_body <- function(path, lines) {
  return(paste0(
    "printf '%s\\n' ",
    paste(shQuote(lines, type = "sh"), collapse = " "),
    " > ",
    shQuote(path, type = "sh")
  ))
}

test_that("the limit cgroup is the outermost of a tie", {
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  script <- write_body(file.path(tree$job, "memory.events"), events_lines(4))
  paths <- batchit::slurm_write(
    list(ok_job("tie", script = script)),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "tie")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_memory_max_bytes 1000000" %in% run[["out"]])
  expect_true("batchit_oom_kill 1" %in% run[["out"]])
})

test_that("a tree with no memory.events reports no limit and no kill count", {
  tmp <- withr::local_tempdir()
  limit_tree(tmp, events = FALSE)
  paths <- batchit::slurm_write(
    list(ok_job("noevents")),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "noevents")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_oom_kill_unavailable" %in% run[["out"]])
  expect_true("batchit_memory_max_unavailable" %in% run[["out"]])
  expect_identical(sum(grepl("^batchit_oom_kill [0-9]", run[["out"]])), 0L)
})

test_that("the default job carries the walk and derives its own cgroup", {
  tmp <- withr::local_tempdir()
  paths <- batchit::slurm_write(list(ok_job("walk")), file.path(tmp, "chain"))
  lines <- readLines(paths[[1]], warn = FALSE)

  expect_null(getOption("batchit.memory_peak_path"))
  expect_true(any(grepl("/proc/self/cgroup", lines, fixed = TRUE)))
  expect_true("batchit_find_limit_cgroup() {" %in% lines)
  expect_true("batchit_find_limit_cgroup" %in% lines)
  expect_true("  batchit_record_memory_max" %in% lines)
  expect_true("  batchit_record_oom_kill" %in% lines)
  skip_without_bash()
  expect_identical(system2("bash", c("-n", shQuote(paths[[1]]))), 0L)
})

test_that("batchit_oom_kill is the kills during the body, not the total", {
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  script <- write_body(file.path(tree$job, "memory.events"), events_lines(5))
  paths <- batchit::slurm_write(
    list(ok_job("delta", script = script)),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "delta")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_oom_kill 2" %in% run[["out"]])
  expect_false("batchit_oom_kill 5" %in% run[["out"]])
})

test_that("a value that is not a count prints the unavailable marker", {
  # The walk runs before the body and picks `job`. The body then writes
  # garbage into the files the exit trap reads.
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  script <- c(
    write_body(file.path(tree$job, "memory.max"), "garbage"),
    write_body(file.path(tree$task, "memory.peak"), "12x34")
  )
  paths <- batchit::slurm_write(
    list(ok_job("garbage", script = paste(script, collapse = "\n"))),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "garbage")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_memory_max_unavailable" %in% run[["out"]])
  expect_identical(
    sum(grepl("batchit_memory_max_bytes", run[["out"]], fixed = TRUE)),
    0L
  )
  expect_true("batchit_peak_memory_unavailable" %in% run[["out"]])
  expect_identical(
    sum(grepl("batchit_memory_peak_bytes", run[["out"]], fixed = TRUE)),
    0L
  )
  expect_true("batchit_oom_kill 0" %in% run[["out"]])
})

# --- the unreclaimable peak --------------------------------------------------
#
# The same fake tree, with memory.current and memory.stat in `cg/job`. The
# stat carries keys that share a prefix with the three the formula reads.

stat_lines <- function(file = 0, shmem = 0, slab = 0) {
  c(
    "anon 1",
    paste("file", file),
    "file_mapped 77",
    paste("shmem", shmem),
    "shmem_thp 5",
    "slab 99",
    paste("slab_reclaimable", slab),
    "slab_unreclaimable 11"
  )
}

# Write memory.current and memory.stat into `dir` now.
write_stat <- function(dir, current, ...) {
  writeLines(as.character(current), file.path(dir, "memory.current"))
  writeLines(stat_lines(...), file.path(dir, "memory.stat"))
}

test_that("the sample before the body counts towards the peak", {
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  write_stat(tree$job, 900)
  script <- write_body(file.path(tree$job, "memory.current"), "100")
  paths <- batchit::slurm_write(
    list(ok_job("first", script = script)),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "first")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_unreclaimable_peak_bytes 900" %in% run[["out"]])
  expect_true("batchit_unreclaimable_sample_seconds 10" %in% run[["out"]])
  # The trap order: end, peak, max, unreclaimable peak, seconds, oom_kill,
  # exit code.
  expect_identical(
    sub(" .*", "", run[["out"]][-1]),
    c(
      "batchit_end",
      "batchit_memory_peak_bytes",
      "batchit_memory_max_bytes",
      "batchit_unreclaimable_peak_bytes",
      "batchit_unreclaimable_sample_seconds",
      "batchit_oom_kill",
      "batchit_exit_code"
    )
  )
  expect_identical(run[["err"]], character(0))
})

test_that("unreclaimable bytes are current less non-shmem file less slab", {
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  write_stat(tree$job, 5000, file = 3000, shmem = 500, slab = 200)
  paths <- batchit::slurm_write(
    list(ok_job("formula")),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "formula")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_unreclaimable_peak_bytes 2300" %in% run[["out"]])
})

test_that("the background loop samples during the body", {
  # About 12 s: the loop takes its first sample 10 s after the body starts.
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  write_stat(tree$job, 100)
  current <- file.path(tree$job, "memory.current")
  script <- c(
    write_body(current, "700"),
    "sleep 11",
    write_body(current, "100")
  )
  paths <- batchit::slurm_write(
    list(ok_job("loop", script = paste(script, collapse = "\n"))),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "loop")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_unreclaimable_peak_bytes 700" %in% run[["out"]])
})

test_that("no sampler process outlives the job script", {
  skip_without_bash()
  skip_if_not(nzchar(Sys.which("setsid")), "needs setsid")
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  write_stat(tree$job, 100)
  # The body prints its own pid. Under setsid that pid also leads the
  # session and the process group, so `ps -g` finds every process it left.
  paths <- batchit::slurm_write(
    list(ok_job("orphan", script = "printf 'body_pid %s\\n' \"$$\"")),
    file.path(tmp, "chain")
  )
  out <- file.path(tmp, "orphan.out")
  status <- system2(
    "setsid",
    c("-w", "bash", shQuote(paths[[1]])),
    stdout = out,
    stderr = file.path(tmp, "orphan.err")
  )
  lines <- readLines(out, warn = FALSE)
  pid <- sub("^body_pid ", "", grep("^body_pid ", lines, value = TRUE))

  expect_identical(status, 0L)
  expect_match(pid, "^[0-9]+$")
  expect_true("batchit_unreclaimable_peak_bytes 100" %in% lines)
  left <- "not checked"
  for (i in 1:10) {
    left <- suppressWarnings(
      system2("ps", c("-o", "pid=", "-g", pid), stdout = TRUE, stderr = FALSE)
    )
    if (length(left) == 0L) {
      break
    }
    Sys.sleep(0.1)
  }
  expect_identical(as.character(left), character(0))
})

test_that("a missing memory.stat prints the unreclaimable marker", {
  tmp <- withr::local_tempdir()
  tree <- limit_tree(tmp)
  writeLines("900", file.path(tree$job, "memory.current"))
  paths <- batchit::slurm_write(
    list(ok_job("nostat")),
    file.path(tmp, "chain")
  )
  run <- run_bash(paths[[1]], tmp, "nostat")

  expect_identical(run[["status"]], 0L)
  expect_true("batchit_unreclaimable_peak_unavailable" %in% run[["out"]])
  expect_identical(
    sum(grepl("batchit_unreclaimable_peak_bytes", run[["out"]], fixed = TRUE)),
    0L
  )
  expect_identical(
    sum(grepl("batchit_unreclaimable_sample_seconds", run[["out"]])),
    0L
  )
})

# --- rejections --------------------------------------------------------------

test_that("slurm_write() rejects a job set it cannot write", {
  tmp <- withr::local_tempdir()
  dir <- file.path(tmp, "chain")

  expect_error(
    batchit::slurm_write(list(ok_job("same"), ok_job("same")), dir),
    "own `name`"
  )
  expect_error(
    batchit::slurm_write(list(ok_job("submit")), dir),
    "MUST NOT take the name"
  )
  expect_error(batchit::slurm_write(list(), dir), "at least one job")
  expect_error(batchit::slurm_write("proj_s1", dir), "slurm_it object")
  expect_error(
    batchit::slurm_write(list(ok_job("proj_s1"), "proj_s2"), dir),
    "`x\\[\\[2\\]\\]`"
  )
})

test_that("slurm_write() rejects a directory a directive cannot carry", {
  tmp <- withr::local_tempdir()
  job <- list(ok_job("proj_s1"))

  expect_error(
    batchit::slurm_write(job, file.path(tmp, "a dir")),
    "whitespace character"
  )
  expect_error(batchit::slurm_write(job, ""), "not whitespace")
  expect_error(batchit::slurm_write(job, c("a", "b")), "one non-NA string")
  withr::with_options(
    list(batchit.memory_peak_path = ""),
    expect_error(
      batchit::slurm_write(job, file.path(tmp, "ok")),
      "not whitespace"
    )
  )
})

# --- the reserved-key prefix rule -------------------------------------------

test_that("slurm_it() rejects an abbreviation of a reserved sbatch key", {
  abbreviations <- c(
    "jo",
    "cp",
    "me",
    "ti",
    "ou",
    "er",
    "ex",
    "req",
    "no",
    "de"
  )
  for (key in abbreviations) {
    expect_error(
      batchit::slurm_it(
        script = "true",
        name = "j",
        cpus = 2,
        mem = "1G",
        time = "01:00:00",
        sbatch = stats::setNames("x", key)
      ),
      "MUST NOT set",
      info = key
    )
  }

  # A name that abbreviates nothing reserved still passes.
  job <- batchit::slurm_it(
    script = "true",
    name = "j",
    cpus = 2,
    mem = "1G",
    time = "01:00:00",
    sbatch = c(partition = "core", "mail-type" = "FAIL", nice = "10")
  )
  expect_identical(names(job[["sbatch"]]), c("partition", "mail-type", "nice"))
})
