# The articles, and the places in the package that send a reader to them.
#
# These tests read the source. A checkout has it two levels up. `R CMD check` of a tarball unpacks it beside
# the installed package, in `00_pkg_src/`.

package_source <- function() {
  candidates <- c(
    testthat::test_path("..", ".."),
    testthat::test_path("..", "..", "00_pkg_src", "batchit")
  )
  found <- dir.exists(file.path(candidates, "vignettes")) &
    file.exists(file.path(candidates, "README.md"))
  if (!any(found)) {
    # The continuous integration sets NOT_CRAN, so there a missing source is a
    # failure. Only tests that a user installed with the package skip.
    testthat::skip_on_cran()
    stop("Found no package source, so the articles are not tested.")
  }
  return(candidates[found][1])
}

# The titles are written here by hand. They do not come from `vignettes/`.
article_titles <- c(
  batchit = "Get started with batchit",
  slurm = "Slurm: write a chain of jobs"
)

read_text <- function(path) {
  return(paste(
    readLines(path, warn = FALSE, encoding = "UTF-8"),
    collapse = "\n"
  ))
}

# Every match of `pattern` in `text`.
all_matches <- function(pattern, text) {
  return(unlist(regmatches(text, gregexpr(pattern, text, perl = TRUE))))
}

# The article of this package that one `vignette()` call names, if any. R parses
# the call, so the quotation marks, the spaces and the order of the arguments do
# not matter. A call that R cannot parse comes back as it stands. No article has
# such a name, so the caller fails instead of missing the call.
named_by_call <- function(call) {
  parsed <- tryCatch(
    as.list(match.call(utils::vignette, str2lang(call))),
    error = function(e) return(NULL)
  )
  if (is.null(parsed)) {
    return(call)
  }
  topic <- parsed[["topic"]]
  package <- parsed[["package"]]
  if (is.call(topic) && identical(topic[[1]], as.name("::"))) {
    package <- as.character(topic[[2]])
    topic <- as.character(topic[[3]])
  }
  if (is.null(topic) || !(is.null(package) || identical(package, "batchit"))) {
    return(character(0))
  }
  return(paste(as.character(topic), collapse = " "))
}

# The articles of this package that `text` names:
#
#   * `vignette()` calls;
#   * addresses on the web, below `articles/` of the site of batchit;
#   * addresses without a host, such as `../articles/<name>.html`, and
#     `../doc/<name>.html`, where an installed package keeps its articles;
#   * with `in_article = TRUE`, a file `<name>.html` without a folder.
#
# A call or an address of another package names no article of this one, and
# `articles/index.html` is the list of the articles.
articles_named_in <- function(text, in_article = FALSE) {
  # A call in a comment or in a string can go over a line end.
  text <- gsub("(?m)^[ \\t]*#+'?", "", text, perl = TRUE)
  text <- gsub("\\\"", "\"", text, fixed = TRUE)
  text <- gsub("\\'", "'", text, fixed = TRUE)

  calls <- all_matches(
    "(?<![A-Za-z0-9._])vignette\\s*(\\((?:[^()]++|(?1))*\\)|\\()",
    text
  )
  topics <- unlist(lapply(calls, named_by_call))

  # `\link[batchit:<file>]{}` leaves out the extension of the file.
  text <- gsub(
    "\\\\link\\[batchit:([^\\]]*?)(?:[.]html)?\\]",
    " \\1.html ",
    text,
    perl = TRUE
  )

  # Take each address on the web out first, from its `//` up to a character
  # that no address holds. What stands before it does not matter.
  end <- "\\s\"'`(){}<>|\\\\\\[\\]"
  web <- paste0(
    "(?i)(?:https?:|(?<![A-Za-z0-9.:/]))//(?:(?!https?://)[^",
    end,
    "])+"
  )
  addresses <- all_matches(web, text)
  text <- gsub(web, " ", text, perl = TRUE)
  site <- paste0(
    "(?i)^(?:https?:)?//papadopoulos-lab[.]github[.]io/batchit/",
    "(?:dev/)?articles/"
  )
  pages <- sub(
    site,
    "",
    grep(site, addresses, value = TRUE, perl = TRUE),
    perl = TRUE
  )
  pages <- sub("[#?&;,].*$", "", pages)
  pages <- sub("[.:!*_]+$", "", pages)

  # An address without a host. A folder of another name in front of it is
  # another package, as in `../../mirai/doc/<name>.html`.
  local <- all_matches(
    paste0(
      "(?<![A-Za-z0-9_.-])(?:[A-Za-z0-9_.-]+/)?(?:articles|doc)/[^",
      end,
      "#?]+?[.]html(?![A-Za-z0-9])"
    ),
    text
  )
  local <- grep(
    "^(?:(?:[.]{1,2}|batchit|dev|docs)/)?(?:articles|doc)/",
    local,
    value = TRUE
  )
  pages <- c(pages, sub("^.*?(articles|doc)/", "", local, perl = TRUE))

  if (in_article) {
    bare <- all_matches(
      "(?<![A-Za-z0-9_./%-])(?:[.]/)?[A-Za-z0-9_.%-]+?[.]html(?![A-Za-z0-9/])",
      text
    )
    pages <- c(pages, sub("^[.]/", "", bare))
  }
  pages <- setdiff(sub("[.]html$", "", pages), c("index", ""))
  return(unique(c(topics, pages)))
}

# The newest release in NEWS.md. An older entry is history: it names an article
# as it was at that release, so an article that went away later is no fault.
newest_news <- function(text) {
  heads <- gregexpr("(?m)^# batchit ", text, perl = TRUE)[[1]]
  end <- if (length(heads) > 1L) heads[[2]] - 1L else nchar(text)
  return(substr(text, heads[[1]], end))
}

# The names in the `contents` of the sections below `articles:` in a pkgdown
# configuration. pkgdown also takes a selector there, such as
# `starts_with("a")`. It comes back as it stands. No article has such a name, so
# the caller fails instead of missing it.
articles_in_index <- function(text) {
  # rmarkdown reads YAML only between two lines of dashes.
  lines <- strsplit(text, "\n", fixed = TRUE)[[1]]
  path <- withr::local_tempfile()
  writeLines(c("---", lines[!grepl("^---\\s*$", lines)], "---"), path)
  sections <- rmarkdown::yaml_front_matter(path)[["articles"]]
  if (!is.null(names(sections))) {
    sections <- list(sections)
  }
  return(unlist(lapply(sections, function(x) return(x[["contents"]]))))
}

# The articles that one file of the package names. `file` is relative to `root`.
# The links of the navigation in `_pkgdown.yml` are addresses.
articles_named_by <- function(root, file) {
  text <- read_text(file.path(root, file))
  if (file == "NEWS.md") {
    text <- newest_news(text)
  }
  named <- articles_named_in(text, in_article = startsWith(file, "vignettes/"))
  if (file == "_pkgdown.yml") {
    named <- unique(c(named, articles_in_index(text)))
  }
  return(named)
}

# A help page as plain words: no comments, no markup, one space between words.
help_text <- function(name) {
  rd <- readLines(
    file.path(package_source(), "man", paste0(name, ".Rd")),
    warn = FALSE
  )
  text <- paste(rd[!startsWith(rd, "%")], collapse = " ")
  text <- gsub("\\\\(code|strong|emph|verb)\\{([^{}]*)\\}", "\\2", text)
  text <- gsub("\\item ", "", text, fixed = TRUE)
  return(gsub("\\s+", " ", text))
}

test_that("the package has the two articles, under their titles", {
  dir <- file.path(package_source(), "vignettes")
  files <- list.files(dir, "[.](Rmd|qmd)$", recursive = TRUE)
  expect_setequal(files, paste0(names(article_titles), ".Rmd"))
  for (name in names(article_titles)) {
    text <- readLines(file.path(dir, paste0(name, ".Rmd")), warn = FALSE)
    title <- article_titles[[name]]
    expect_true(paste0("title: \"", title, "\"") %in% text, info = name)
    index <- paste0("  %\\VignetteIndexEntry{", title, "}")
    expect_true(index %in% text, info = name)
  }
})

# One text for each form, and the names it holds, written by hand. No name here is
# a real article.
page <- "https://papadopoulos-lab.github.io/batchit/articles/aa.html"
reference_forms <- list(
  "call, double quotes" = list("See `vignette(\"aa\")`.", "aa"),
  "call, single quotes" = list("See `vignette('aa')`.", "aa"),
  "call, spaces" = list("See `vignette ( \"aa\" )`.", "aa"),
  "call, package" = list("vignette(\"aa\", package = \"batchit\")", "aa"),
  "call, package without a name" = list("vignette('aa', 'batchit')", "aa"),
  "call, package first" = list("vignette(package = \"batchit\", \"aa\")", "aa"),
  "call, topic by name" = list("utils::vignette(topic = 'aa')", "aa"),
  "call, package::topic" = list("vignette(batchit::aa)", "aa"),
  "call, line end" = list(
    "vignette(\n  \"aa\",\n  package = \"batchit\"\n)",
    "aa"
  ),
  "call, line end in roxygen" = list("#' `vignette(\n#'   \"aa\")`", "aa"),
  "call, line end in a comment" = list("  # vignette(\n  #   \"aa\")", "aa"),
  "call, in a string" = list("stop(\"see vignette(\\\"aa\\\")\")", "aa"),
  "call, in a string, single quotes" = list(
    "stop('see vignette(\\'aa\\')')",
    "aa"
  ),
  "call, in \\code{}" = list("\\code{vignette(\"aa\")}, \"Title\".", "aa"),
  "call, in \\link[]{}" = list("\\link[=run]{vignette(\"aa\")}", "aa"),
  "two calls" = list("vignette(\"aa\") and vignette('bb')", c("aa", "bb")),
  "a call that is not closed" = list("vignette(\"aa\"", "vignette("),
  "web, bare" = list(paste("See", page, "for more."), "aa"),
  "web, end of a sentence" = list(paste0("See ", page, "."), "aa"),
  "web, after a word" = list(paste0("Guide:", page), "aa"),
  "web, \\url{}" = list(paste0("\\url{", page, "}"), "aa"),
  "web, \\url{} with a fragment" = list(paste0("\\url{", page, "#b-c}"), "aa"),
  "web, \\href{}{}" = list(paste0("\\href{", page, "}{Guide}"), "aa"),
  "web, second part of \\href{}{}" = list(
    paste0("\\href{x}{", page, "}"),
    "aa"
  ),
  "web, angle brackets" = list(paste0("<", page, ">"), "aa"),
  "web, double quotes" = list(paste0("<a href=\"", page, "\">"), "aa"),
  "web, single quotes" = list(paste0("<a href='", page, "'>"), "aa"),
  "web, no quotes" = list(paste0("<a href=", page, ">"), "aa"),
  "web, round brackets" = list(paste0("[Guide](", page, ")"), "aa"),
  "web, round brackets and a title" = list(
    paste0("[Guide](", page, " \"T\")"),
    "aa"
  ),
  "web, square brackets" = list(paste0("[", page, "]"), "aa"),
  "web, definition" = list(paste0("[guide]: ", page), "aa"),
  "web, backticks" = list(paste0("`", page, "`"), "aa"),
  "web, bold" = list(paste0("**", page, "**"), "aa"),
  "web, table" = list(paste0("|", page, "|"), "aa"),
  "web, query" = list(paste0("<", page, "?b=c>"), "aa"),
  "web, two with a comma" = list(
    paste0(page, ",", sub("aa", "bb", page)),
    c("aa", "bb")
  ),
  "web, http" = list(
    "<http://papadopoulos-lab.github.io/batchit/articles/aa>",
    "aa"
  ),
  "web, capitals" = list(
    "HTTPS://Papadopoulos-Lab.GitHub.io/batchit/articles/aa.html",
    "aa"
  ),
  "web, no scheme" = list(
    "href=\"//papadopoulos-lab.github.io/batchit/articles/aa\"",
    "aa"
  ),
  "web, no extension" = list(
    "<https://papadopoulos-lab.github.io/batchit/articles/aa>",
    "aa"
  ),
  "web, dev" = list(
    "<https://papadopoulos-lab.github.io/batchit/dev/articles/aa.html>",
    "aa"
  ),
  "local, round brackets" = list("[Guide](articles/aa.html)", "aa"),
  "local, fragment" = list("[Guide](articles/aa.html#b-c)", "aa"),
  "local, from below" = list("[Guide](../articles/aa.html)", "aa"),
  "local, single quotes" = list("<a href='articles/aa.html'>", "aa"),
  "local, YAML" = list("href: articles/aa.html\ntext: \"Guide\"", "aa"),
  "local, \\href{}{}" = list("\\href{../articles/aa.html}{Guide}", "aa"),
  "local, installed" = list("\\href{../doc/aa.html}{Guide}", "aa"),
  "local, \\link[]{}" = list("\\link[batchit:../doc/aa]{Guide}", "aa"),
  "local, \\link[]{} with the extension" = list(
    "\\link[batchit:../doc/aa.html]{Guide}",
    "aa"
  ),
  "none: no topic" = list(
    "Call `vignette()` or `vignette(package = \"batchit\")`.",
    NULL
  ),
  "none: another function" = list(
    "browseVignettes(\"aa\"); my_vignette(\"aa\")",
    NULL
  ),
  "none: another package" = list("vignette(\"aa\", package = \"mirai\")", NULL),
  "none: another package, with ::" = list("vignette(mirai::aa)", NULL),
  "none: another site" = list(
    "\\url{https://testthat.r-lib.org/articles/aa.html}",
    NULL
  ),
  "none: another site of the lab" = list(
    "<https://papadopoulos-lab.github.io/swereg/articles/aa.html>",
    NULL
  ),
  "none: another installed package" = list(
    "\\href{../../mirai/doc/aa.html}{Guide}",
    NULL
  ),
  "none: the list of articles" = list("[All](articles/index.html)", NULL),
  "none: a help page" = list(
    "[Run](reference/aa.html), \\link[=aa]{run}",
    NULL
  ),
  "none: a help page on the web" = list(
    "\\url{https://papadopoulos-lab.github.io/batchit/reference/aa.html}",
    NULL
  )
)

# These name an article only when they stand in an article.
bare_forms <- list(
  "bare, round brackets" = "[Guide](aa.html)",
  "bare, fragment" = "[Guide](aa.html#b-c)",
  "bare, line end" = "[Guide](\n  aa.html \"Title\")",
  "bare, ./" = "[Guide](./aa.html)",
  "bare, angle brackets" = "[Guide](<aa.html>)",
  "bare, definition" = "[guide]: aa.html",
  "bare, double quotes" = "<a href = \"aa.html#b\">",
  "bare, single quotes" = "<a href='aa.html'>",
  "bare, no quotes" = "<a href=aa.html>"
)

# One file of each kind that the package test reads.
file_kinds <- c(
  "R/a.R",
  "man/a.Rd",
  "README.md",
  "index.md",
  "DESIGN.md",
  "NEWS.md",
  "_pkgdown.yml",
  "vignettes/a.Rmd"
)

test_that("the finder of article names knows each form, in each kind of file", {
  root <- withr::local_tempdir()
  for (folder in c("R", "man", "vignettes")) {
    dir.create(file.path(root, folder))
  }
  found_in <- function(file, text) {
    head <- if (file == "NEWS.md") "# batchit 1\n" else character(0)
    if (file == "_pkgdown.yml") {
      # Most forms are no YAML, so they stand in a comment.
      text <- gsub("(?m)^(?![ \\t]*#)", "# ", text, perl = TRUE)
    }
    writeLines(c(head, text), file.path(root, file))
    return(as.character(articles_named_by(root, file)))
  }
  for (form in names(reference_forms)) {
    text <- reference_forms[[form]][[1]]
    expected <- as.character(reference_forms[[form]][[2]])
    for (file in file_kinds) {
      expect_identical(
        found_in(file, text),
        expected,
        info = paste0(form, " | ", file)
      )
    }
  }
  for (form in names(bare_forms)) {
    for (file in file_kinds) {
      expected <- if (file == "vignettes/a.Rmd") "aa" else character(0)
      found <- found_in(file, bare_forms[[form]])
      expect_identical(found, expected, info = paste0(form, " | ", file))
    }
  }
  no_article <- "[All](index.html), [Run](../reference/aa.html), [Below](#aa)"
  expect_identical(
    found_in("vignettes/a.Rmd", no_article),
    character(0),
    info = "none: in an article"
  )
})

test_that("the finder reads the index and the navigation of _pkgdown.yml", {
  # The names are written by hand. No name here is a real article.
  cases <- list(
    "index" = list(
      "articles:\n- title: T\n  contents:\n  - aa\n  - bb",
      c("aa", "bb")
    ),
    "index, two sections" = list(
      "articles:\n- title: T\n  contents: aa\n- title: U\n  contents:\n  - bb",
      c("aa", "bb")
    ),
    "index, on one line" = list(
      "articles:\n- contents: [aa, 'bb']",
      c("aa", "bb")
    ),
    "index, one section without a list" = list(
      "articles:\n  contents:\n  - aa",
      "aa"
    ),
    "index, after a line of dashes" = list(
      "---\narticles:\n- contents:\n  - aa",
      "aa"
    ),
    "index, a selector" = list(
      "articles:\n- contents:\n  - starts_with(\"aa\")",
      "starts_with(\"aa\")"
    ),
    "navigation, a link" = list(
      "navbar:\n  components:\n    guide:\n      text: G\n      href: articles/aa.html",
      "aa"
    ),
    "navigation, a menu" = list(
      "navbar:\n  components:\n    guide:\n      menu:\n      - text: G\n        href: articles/aa.html",
      "aa"
    ),
    "none: the reference index" = list(
      "reference:\n- contents:\n  - aa",
      character(0)
    ),
    "none: the order of the navigation" = list(
      "navbar:\n  structure:\n    left: [articles, news]",
      character(0)
    )
  )
  root <- withr::local_tempdir()
  for (form in names(cases)) {
    writeLines(cases[[form]][[1]], file.path(root, "_pkgdown.yml"))
    found <- as.character(articles_named_by(root, "_pkgdown.yml"))
    expect_identical(found, cases[[form]][[2]], info = form)
  }
})

test_that("only the newest release of NEWS.md must name articles that exist", {
  news <- "# batchit 2\n\n- See `vignette('aa')`.\n\n# batchit 1\n\n- `vignette('bb')`."
  expect_identical(articles_named_in(newest_news(news)), "aa")
  expect_identical(
    articles_named_in(newest_news("# batchit 1\n`vignette('bb')`")),
    "bb"
  )
})

test_that("each article that the package names exists", {
  root <- package_source()
  files <- c(
    file.path("R", list.files(file.path(root, "R"))),
    file.path("man", list.files(file.path(root, "man"), "[.]Rd$")),
    file.path(
      "vignettes",
      list.files(
        file.path(root, "vignettes"),
        "[.](Rmd|qmd)$",
        recursive = TRUE
      )
    ),
    "README.md",
    "NEWS.md"
  )
  # A built package leaves these three out, so only a checkout has them.
  extra <- c("DESIGN.md", "index.md", "_pkgdown.yml")
  files <- c(files, extra[file.exists(file.path(root, extra))])
  for (file in files) {
    missing <- setdiff(articles_named_by(root, file), names(article_titles))
    expect_identical(missing, character(0), info = file)
  }
})

test_that("the README names both articles, with their titles and addresses", {
  text <- read_text(file.path(package_source(), "README.md"))
  for (name in names(article_titles)) {
    link <- paste0(
      "[**",
      article_titles[[name]],
      "**]",
      "(https://papadopoulos-lab.github.io/batchit/articles/",
      name,
      ".html)"
    )
    expect_true(grepl(link, text, fixed = TRUE), info = name)
  }
})

test_that("each help page of the Slurm functions names the Slurm article", {
  pages <- c(
    "slurm_it",
    "slurm_write",
    "slurm_submit",
    "slurm_status",
    "inside_slurm_job"
  )
  for (page in pages) {
    text <- help_text(page)
    pointer <- paste0(
      "vignette(\"slurm\"), \"",
      article_titles[["slurm"]],
      "\""
    )
    expect_true(grepl(pointer, text, fixed = TRUE), info = page)
    expect_false(
      grepl("vignette(\"batchit\")", text, fixed = TRUE),
      info = page
    )
  }
})

test_that("the error of the code check names the article that holds its blind spots", {
  message <- tryCatch(
    run_and_collect(
      fn = function(x) not_defined_anywhere(x),
      items = list(list(x = 1)),
      n_workers = 1
    ),
    error = conditionMessage
  )
  expect_match(
    message,
    "see the \"Get started with batchit\" vignette",
    fixed = TRUE
  )

  path <- file.path(package_source(), "vignettes", "batchit.Rmd")
  text <- gsub("\\s+", " ", read_text(path))
  blind_spots <- paste(
    "`get()`, `eval(parse())` and a string-based `do.call()` are all indirect",
    "lookups."
  )
  expect_true(grepl(blind_spots, text, fixed = TRUE))
})

test_that("the help page holds each point of the atomic-write guarantee, in its phase", {
  text <- help_text("run_and_write_files_atomically")

  # The text from each heading up to the next one.
  headings <- c(
    "The guarantee, and its boundary.",
    "BEFORE THE FIRST REPLACEMENT:",
    "DURING THE REPLACEMENT LOOP:",
    "AFTER THE MARKER IS WRITTEN:",
    "A timeout is NOT confined to one phase",
    "batchit never treats an existing output file as a reason to skip an item.",
    "The guarantee is per item, not per call.",
    "There are two ways for fn to produce its declared outputs"
  )
  start <- vapply(
    headings,
    function(h) return(as.integer(regexpr(h, text, fixed = TRUE))),
    integer(1)
  )
  expect_true(
    all(start > 0L),
    info = paste(headings[start < 0L], collapse = "; ")
  )
  expect_false(is.unsorted(start))
  part <- function(i) return(substr(text, start[[i]], start[[i + 1L]] - 1L))

  # One entry for each fact. A sentence with two facts has two entries.
  points <- list(
    c(
      "batchit stages every one of an item's declared outputs before it replaces any final file.",
      "Each staged file goes to a temporary file in its final destination's own directory.",
      "batchit then replaces the final files one at a time,",
      "by rename,",
      "and writes the commit marker last.",
      "The guarantee differs across those three phases."
    ),
    c(
      "fully covered.",
      "The item can fail here in four ways:",
      "an error in fn;",
      "a \"return\" value whose names do not match the declared outputs;",
      "a declared output a \"staged_writer\" never wrote;",
      "a failure serializing a staged file.",
      "In each case NO declared output is touched,",
      "whatever was already at those paths",
      "(or nothing, if they didn't exist)",
      "is left untouched.",
      "The item's own previous marker is removed before the first replacement,",
      "so it does not survive even here."
    ),
    c(
      "not transactional.",
      "A kill or",
      "a rename failure partway through it",
      "can leave some of the item's outputs replaced and others not.",
      "batchit never rolls back a final it already renamed.",
      "An individual file is not left half-written,",
      "since rename replacement is atomic under the filesystem semantics batchit supports.",
      "But the SET can be torn,",
      "a torn set has no valid marker vouching for it."
    ),
    c(
      "committed,",
      "even if the call reports failure.",
      "The worker serializes its result envelope only after it commits.",
      "That serialization can fail,",
      "or the worker can be killed in that window.",
      "Every final",
      "and the marker are then correctly in place,",
      "while the item is reported as failed."
    ),
    c(
      "it measures the worker's whole lifetime",
      "can land in any of the three.",
      "A timeout can kill the worker in the middle of the commit.",
      "Do not read \"timeout\" as a pre-replacement failure."
    ),
    c(
      "It schedules every item,",
      "subject only to validation",
      "or an earlier failure stopping the call first."
    ),
    c(
      "When one item fails the call stops,",
      "items that already committed keep their files.",
      "batchit does not undo them."
    )
  )
  for (i in seq_along(points)) {
    for (point in points[[i]]) {
      expect_true(grepl(point, part(i), fixed = TRUE), info = point)
    }
  }

  # The Advanced section describes the marker.
  marker <- sub("^.*\\\\section\\{Advanced\\}", "", text)
  marker <- sub("\\\\examples\\{.*$", "", marker)
  facts <- c(
    "After an item commits successfully,",
    "batchit leaves a small bookkeeping file named .batchit__<item id>,",
    "as its own record that this run finished writing every declared file.",
    "The marker tells a complete commit from a torn one.",
    "There is ONE marker per item,",
    "in the directory of that item's lexicographically first declared output path.",
    "That is beside the outputs when they share a directory,",
    "and in one of them when they do not.",
    "Do not create,",
    "read,",
    "or rely on a file with that name yourself.",
    "batchit manages it entirely,"
  )
  for (point in facts) {
    expect_true(grepl(point, marker, fixed = TRUE), info = point)
  }

  # The argument `items` gives the rule for an id.
  id_rule <- c(
    "An item id MUST NOT contain /",
    "or \\\\,",
    "because batchit builds an internal bookkeeping filename from it;"
  )
  for (point in id_rule) {
    expect_true(grepl(point, text, fixed = TRUE), info = point)
  }

  # The rule for an id holds for both functions that write files.
  streaming <- help_text("stream_from_parent_and_write_files_atomically")
  streaming_rule <- c(
    "An id MUST NOT contain /",
    "or \\\\,",
    "because batchit builds the name of the marker file from it."
  )
  for (point in streaming_rule) {
    expect_true(grepl(point, streaming, fixed = TRUE), info = point)
  }
})

test_that("the article sends the reader to the help page for the whole guarantee", {
  path <- file.path(package_source(), "vignettes", "batchit.Rmd")
  text <- gsub("\\s+", " ", read_text(path))
  link <- paste0(
    "[`?run_and_write_files_atomically`]",
    "(https://papadopoulos-lab.github.io/batchit/reference/",
    "run_and_write_files_atomically.html) states the whole guarantee."
  )
  expect_true(grepl(link, text, fixed = TRUE))

  # The one instruction of the guarantee that only the article gives.
  advice <- "Do not read \"timeout\" as a pre-replacement failure."
  expect_true(grepl(advice, text, fixed = TRUE), info = advice)
})

test_that("the old addresses of the Slurm sections still lead to the Slurm article", {
  path <- file.path(package_source(), "vignettes", "batchit.Rmd")
  text <- read_text(path)
  stub <- sub(".*\n## Slurm: write a chain of jobs\n(.*?)\n## .*", "\\1", text)
  ids <- c(
    "writing-and-submitting-are-two-calls",
    "set--euo-pipefail-changes-what-your-script-means",
    "what-the-tests-of-submit-sh-do-not-prove"
  )
  for (id in ids) {
    expect_true(
      grepl(paste0("<span id=\"", id, "\">"), stub, fixed = TRUE),
      info = id
    )
  }
  expect_true(grepl(
    "[Slurm: write a chain of jobs](slurm.html)",
    stub,
    fixed = TRUE
  ))
})
