# Batch GeoTrees ALS (LAStools + COPC) - um tile por vez, com retomada
#
# Script dedicado ao processamento de nuvens Cloud Optimized Point Cloud
# (.copc.laz / .copc.las) no fluxo GeoTrees / Global Canopy Atlas com LAStools.
#
# Reaproveita toda a orquestracao de batch_geotrees_als_lastools.R (articulacao
# IGC, pre-filtro e registro na API leucaena.earth, GPKG, NAS, ETA, retomada)
# e adiciona suporte e otimizacoes nativas para COPC:
#   1. Prioriza .copc.laz/.copc.las sobre .laz/.las quando ambos existem para o
#      mesmo tile_id (e suporta --copc-only / COPC_ONLY=true).
#   2. SKIP_HOLES acelerado pela ordem octree LOD do COPC via `las2las64 -subseq`
#      (no COPC 1.4 os primeiros pontos estao nos niveis rasos 0..1 da octree,
#      cobrindo o tile inteiro uniformemente em ~1.5-2s em vez de ~90s).
#   3. Staging COPC -> LAZ/LAS padrao no _inbox via `las2las64` preservando o
#      VLR de projecao (LASF_Projection) e removendo a hierarquia COPC para
#      compatibilidade total com lasindex64 e lastile64 do pipeline GeoTrees.
#      Com --copc-stage-format las (ou COPC_STAGE_FORMAT=las), evita a
#      recompressao LAZ no staging para maior velocidade em disco local.
#
# Uso:
#   Rscript /work/scripts/batch_geotrees_als_lastools_copc.R
#   Rscript /work/scripts/batch_geotrees_als_lastools_copc.R --copc-only
#   Rscript /work/scripts/batch_geotrees_als_lastools_copc.R --copc-stage-format las
#   Rscript /work/scripts/batch_geotrees_als_lastools_copc.R --copc-hole-depth 2 --dry-run

copc_this_dir <- function() {
  cmd <- commandArgs(trailingOnly = FALSE)
  hit <- grep("^--file=", cmd, value = TRUE)
  if (length(hit)) {
    return(dirname(normalizePath(sub("^--file=", "", hit[[1]]), winslash = "/")))
  }
  for (i in rev(seq_len(sys.nframe()))) {
    ofile <- sys.frame(i)$ofile
    if (!is.null(ofile)) return(dirname(normalizePath(ofile, winslash = "/")))
  }
  getwd()
}

.copc_base_script <- file.path(copc_this_dir(), "batch_geotrees_als_lastools.R")
if (!file.exists(.copc_base_script)) {
  stop("Script base nao encontrado: ", .copc_base_script, call. = FALSE)
}

# Carrega o script base sem disparar main() (protegido por is_entry() no base).
source(.copc_base_script, local = FALSE)

VERSION <- "1.6.5-lastools-copc"
COPC_SCRIPT_NAME <- "batch_geotrees_als_lastools_copc.R"

is_copc_path <- function(x) {
  grepl("\\.copc\\.(laz|las)$", as.character(x), ignore.case = TRUE)
}

# ---------------------------------------------------------------------------
# Opcoes CLI / .env especificas de COPC
# ---------------------------------------------------------------------------

.base_parse_cli <- parse_cli
.base_help_text <- help_text

parse_cli <- function(argv) {
  copc_only <- NA
  copc_hole_points <- NA_integer_
  copc_stage_format <- ""
  rest <- character()

  i <- 1L
  while (i <= length(argv)) {
    a <- argv[[i]]
    if (a == "--copc-only") {
      copc_only <- TRUE
      i <- i + 1L
      next
    }
    if (a == "--no-copc-only") {
      copc_only <- FALSE
      i <- i + 1L
      next
    }
    if (a %in% c("--copc-hole-points", "--copc-hole-depth")) {
      if (i == length(argv)) stop("Faltou valor para ", a, call. = FALSE)
      copc_hole_points <- suppressWarnings(as.integer(argv[[i + 1L]]))
      if (is.na(copc_hole_points) || copc_hole_points < 1000L) {
        stop("--copc-hole-points precisa ser inteiro >= 1000.", call. = FALSE)
      }
      i <- i + 2L
      next
    }
    if (a == "--copc-stage-format") {
      if (i == length(argv)) stop("Faltou valor para --copc-stage-format", call. = FALSE)
      copc_stage_format <- tolower(trimws(argv[[i + 1L]]))
      i <- i + 2L
      next
    }
    rest <- c(rest, a)
    i <- i + 1L
  }

  opt <- .base_parse_cli(rest)

  if (is.na(copc_only)) {
    v <- trimws(Sys.getenv("COPC_ONLY", ""))
    copc_only <- if (nzchar(v)) parse_bool_loose(v, default = FALSE) else FALSE
  }
  if (is.na(copc_hole_points)) {
    v <- trimws(Sys.getenv("COPC_HOLE_POINTS", ""))
    if (nzchar(v)) {
      d <- suppressWarnings(as.integer(v))
      copc_hole_points <- if (!is.na(d) && d >= 1000L) d else 250000L
    } else {
      copc_hole_points <- 250000L
    }
  }
  if (!nzchar(copc_stage_format)) {
    copc_stage_format <- tolower(trimws(Sys.getenv("COPC_STAGE_FORMAT", "laz")))
  }
  if (!copc_stage_format %in% c("laz", "las")) {
    stop("COPC_STAGE_FORMAT / --copc-stage-format deve ser 'laz' ou 'las'.", call. = FALSE)
  }

  opt$copc_only <- isTRUE(copc_only)
  opt$copc_hole_points <- as.integer(copc_hole_points)
  opt$copc_stage_format <- copc_stage_format

  options(
    geotrees.copc_only = opt$copc_only,
    geotrees.copc_hole_points = opt$copc_hole_points,
    geotrees.copc_stage_format = opt$copc_stage_format
  )
  opt
}

help_text <- function() {
  c(
    .base_help_text(),
    "",
    "Opcoes COPC (batch_geotrees_als_lastools_copc.R):",
    "  --copc-only             Processa apenas .copc.laz/.copc.las (ou env COPC_ONLY=true).",
    "  --no-copc-only          Aceita .copc.laz (com prioridade) e .laz/.las padrao (padrao).",
    "  --copc-hole-points N    Pontos dos niveis rasos da octree COPC lidos no SKIP_HOLES",
    "                          (padrao 250000; env COPC_HOLE_POINTS). ~60x mais rapido.",
    "  --copc-stage-format FMT Formato de staging no _inbox para COPC: 'laz' (padrao, menor disco)",
    "                          ou 'las' (mais rapido, sem recompressao LAZ; env COPC_STAGE_FORMAT)."
  )
}

# ---------------------------------------------------------------------------
# Inventario: prioridade para .copc.laz/.copc.las (+ suporte a --copc-only)
# ---------------------------------------------------------------------------

dedupe_lidar <- function(files) {
  say("Inventario [COPC]: ", length(files), " arquivo(s).")
  vazio <- data.table::data.table(
    laz_path = character(), laz_nome = character(),
    tile_id = character(), tamanho_mb = numeric()
  )
  if (!length(files)) return(list(dt = vazio, n_dup = 0L))

  copc_only <- isTRUE(getOption("geotrees.copc_only", FALSE))
  copc_mask <- is_copc_path(files)
  n_copc <- sum(copc_mask)
  n_std <- length(files) - n_copc

  if (copc_only) {
    if (n_std > 0L) {
      say("COPC_ONLY=true: ignorando ", n_std, " arquivo(s) .laz/.las nao-COPC.")
    }
    files <- files[copc_mask]
    if (!length(files)) return(list(dt = vazio, n_dup = 0L))
    say("Inventario [COPC]: ", length(files), " arquivo(s) .copc.laz/.copc.las.")
  } else if (n_copc > 0L) {
    say(
      "Inventario [COPC]: ", n_copc, " arquivo(s) COPC + ", n_std,
      " arquivo(s) LAZ/LAS padrao (COPC tem prioridade em duplicatas)."
    )
  }

  files_dt <- data.table::data.table(laz_path = files)
  files_dt[, laz_nome := basename(laz_path)]
  files_dt[, tile_id := toupper(strip_lidar_ext(laz_nome))]
  files_dt[, is_copc := is_copc_path(laz_nome)]

  n <- nrow(files_dt)
  sizes <- numeric(n)
  say_debug("Lendo o tamanho de cada arquivo para desempate de duplicatas.")
  chunk <- 200L
  for (i in seq.int(1L, n, by = chunk)) {
    j <- min(n, i + chunk - 1L)
    info <- file.info(files_dt$laz_path[i:j])
    sizes[i:j] <- ifelse(is.na(info$size), 0, info$size)
  }
  files_dt[, tamanho_bytes := sizes]
  # No pipeline _copc, prioriza .copc.laz (-is_copc) e depois o maior arquivo.
  data.table::setorder(files_dt, tile_id, -is_copc, -tamanho_bytes)
  n_dup <- as.integer(nrow(files_dt) - data.table::uniqueN(files_dt$tile_id))
  files_dt <- files_dt[!duplicated(tile_id)]
  files_dt[, tamanho_mb := round(tamanho_bytes / 1024^2, 2)]
  files_dt[, c("tamanho_bytes", "is_copc") := NULL]
  say("Inventario unico [COPC]: ", nrow(files_dt), " | duplicados deixados de lado: ", n_dup, ".")
  list(dt = files_dt, n_dup = n_dup)
}

# ---------------------------------------------------------------------------
# SKIP_HOLES acelerado pela octree LOD do COPC (-subseq 0 N)
# ---------------------------------------------------------------------------

.base_laz_hole_check_superfast <- laz_hole_check_superfast

laz_hole_check_copc_lod <- function(
    laz_path,
    path_lastools = "",
    max_points = 250000L,
    cell_m = 250,
    border_cells = 1L,
    min_hole_m2 = 10000
) {
  t0 <- proc.time()[["elapsed"]]
  las2las <- find_las2las_bin(path_lastools)
  if (!nzchar(las2las)) return(NULL)

  tmp_laz <- tempfile(pattern = "copc_lod_", fileext = ".laz")
  on.exit(if (file.exists(tmp_laz)) unlink(tmp_laz, force = TRUE), add = TRUE)

  # Em COPC 1.4 os pontos sao armazenados em ordem de octree (nivel 0, nivel 1, ...),
  # entao os primeiros N pontos cobrem todo o tile de forma espacialmente uniforme.
  args <- c("-i", laz_path, "-subseq", "0", as.character(as.integer(max_points)), "-o", tmp_laz)
  rc <- suppressWarnings(system2(las2las, args = args, stdout = TRUE, stderr = TRUE))
  st <- attr(rc, "status")
  if ((!is.null(st) && !identical(as.integer(st), 0L)) ||
      !file.exists(tmp_laz) || isTRUE(file.info(tmp_laz)$size <= 0)) {
    return(NULL)
  }

  chk <- .base_laz_hole_check_superfast(
    tmp_laz,
    cell_m = cell_m,
    subsample = 1L,
    border_cells = border_cells,
    min_hole_m2 = min_hole_m2
  )
  if (nzchar(chk$erro)) return(NULL)
  chk$elapsed_s <- proc.time()[["elapsed"]] - t0
  chk
}

tile_skip_holes_decision <- function(laz_path, opt) {
  thr <- opt$skip_holes
  out <- list(skip = FALSE, motivo = "", largest_ha = 0, elapsed_s = 0, erro = "")
  if (is.null(thr) || length(thr) < 1L || is.na(thr) || !is.finite(thr) || thr <= 0) {
    return(out)
  }
  min_m2 <- as.numeric(thr) * 10000
  lp <- as.character(laz_path %||% "")
  chk <- NULL
  used_octree <- FALSE

  if (is_copc_path(lp)) {
    n_pts <- as.integer(opt$copc_hole_points %||% getOption("geotrees.copc_hole_points", 250000L))
    chk <- laz_hole_check_copc_lod(
      lp,
      path_lastools = as.character(opt$path_lastools %||% ""),
      max_points = n_pts,
      cell_m = 250,
      border_cells = 1L,
      min_hole_m2 = min_m2
    )
    if (!is.null(chk)) {
      used_octree <- TRUE
      say_debug(sprintf("  SKIP_HOLES via octree COPC (%d pts) em %.2fs", n_pts, chk$elapsed_s))
    } else {
      say_debug("  SKIP_HOLES octree COPC falhou; usando fallback lidR padrao.")
    }
  }

  if (is.null(chk)) {
    chk <- .base_laz_hole_check_superfast(
      lp,
      cell_m = 250,
      subsample = 20L,
      border_cells = 1L,
      min_hole_m2 = min_m2
    )
  }

  out$largest_ha <- chk$largest_hole_ha
  out$elapsed_s <- chk$elapsed_s
  out$erro <- chk$erro
  if (nzchar(chk$erro)) return(out)

  if (isTRUE(chk$largest_hole_ha >= thr)) {
    out$skip <- TRUE
    out$motivo <- sprintf(
      "buraco interior %.1f ha >= SKIP_HOLES %.0f ha (%s)",
      chk$largest_hole_ha,
      thr,
      if (used_octree) "copc-octree-lod" else "superfast"
    )
  }
  out
}

# ---------------------------------------------------------------------------
# Staging COPC no _inbox (suporta .laz ou .las sem recompressao)
# ---------------------------------------------------------------------------

.base_link_into_inbox <- link_into_inbox

link_into_inbox <- function(src, inbox, type_file, path_lastools = "") {
  if (!is_copc_path(basename(src))) {
    return(.base_link_into_inbox(src, inbox, type_file, path_lastools = path_lastools))
  }
  dir.create(inbox, recursive = TRUE, showWarnings = FALSE)
  old <- list.files(inbox, full.names = TRUE, all.files = TRUE, no.. = TRUE)
  if (length(old)) unlink(old, recursive = TRUE, force = TRUE)

  las2las <- find_las2las_bin(path_lastools)
  if (!nzchar(las2las)) {
    stop("Arquivo COPC requer las2las64 para staging no inbox, mas binario nao foi encontrado.", call. = FALSE)
  }

  stem <- strip_lidar_ext(basename(src))
  out_fmt <- tolower(as.character(type_file))
  if (!out_fmt %in% c("laz", "las")) out_fmt <- "laz"
  dest <- file.path(inbox, paste0(stem, ".", out_fmt))

  t0 <- proc.time()[["elapsed"]]
  say(sprintf(
    "  [COPC] Materializando %s -> %s via las2las64 (preservando CRS)...",
    basename(src), basename(dest)
  ))
  # las2las64 remove automaticamente o VLR/EVLR 'copc' e mantem LASF_Projection.
  args <- c("-i", src, "-o", dest)
  rc <- suppressWarnings(system2(las2las, args = args, stdout = TRUE, stderr = TRUE))
  st <- attr(rc, "status")
  if ((!is.null(st) && !identical(as.integer(st), 0L)) ||
      !file.exists(dest) || isTRUE(file.info(dest)$size <= 0)) {
    msg <- paste(utils::tail(as.character(rc), 8L), collapse = " | ")
    stop("Falha ao materializar COPC com las2las64: ", msg, call. = FALSE)
  }
  dt_s <- proc.time()[["elapsed"]] - t0
  sz_mb <- file.info(dest)$size / 1024^2
  say(sprintf("  [COPC] Staging pronto em %.1fs (%.1f MB, formato %s).", dt_s, sz_mb, toupper(out_fmt)))
  dest
}

# Ajusta type_file em run_one() quando COPC_STAGE_FORMAT=las
.base_run_one <- run_one

run_one <- function(src, opt, paths, inbox, metadata, epsg_proc = NA_integer_) {
  if (!is_copc_path(basename(src)) || identical(opt$copc_stage_format %||% "laz", "laz")) {
    return(.base_run_one(src, opt, paths, inbox, metadata, epsg_proc = epsg_proc))
  }
  # Para COPC com COPC_STAGE_FORMAT=las: converte para .las sem recompressao LAZ.
  type_file <- "las"
  say("  [1/4] Preparando COPC -> LAS no inbox (sem recompressao LAZ)...")
  dest <- link_into_inbox(src, inbox, type_file, path_lastools = opt$path_lastools)
  stem <- tools::file_path_sans_ext(basename(dest))
  zone <- utm_zone_folder(epsg_proc)
  staging_root <- paths$staging
  out_staging <- file.path(staging_root, stem)
  out_final <- file.path(paths$processed, zone, stem)
  dir.create(paths$processed, recursive = TRUE, showWarnings = FALSE)
  dir.create(paths$tmp, recursive = TRUE, showWarnings = FALSE)
  dir.create(paths$logs, recursive = TRUE, showWarnings = FALSE)
  kill_stray_lastools()
  wipe_dir_contents(paths$tmp)
  wipe_dir_contents(staging_root)
  dir.create(staging_root, recursive = TRUE, showWarnings = FALSE)
  logfile <- file.path(paths$logs, paste0(toupper(stem), "_issues.csv"))
  pipe_log <- file.path(paths$logs, paste0(toupper(stem), "_pipeline.log"))
  if (file.exists(logfile)) unlink(logfile)
  if (file.exists(pipe_log)) unlink(pipe_log)
  Sys.setenv(
    OPENBLAS_NUM_THREADS = "1",
    OMP_NUM_THREADS = "1",
    MKL_NUM_THREADS = "1",
    VECLIB_MAXIMUM_THREADS = "1",
    NUMEXPR_NUM_THREADS = "1"
  )
  say(
    "  [2/4] Pipeline GeoTrees/LAStools em andamento",
    if (isTRUE(opt$debug)) "..." else paste0(" (log: ", pipe_log, ")...")
  )
  t0 <- Sys.time()
  status <- tryCatch(
    with_pipeline_output(
      process.dataset(
        name_job = opt$name_job,
        type_file = type_file,
        dir_dataset = inbox,
        dir_processed = staging_root,
        tmpdir_processing = paths$tmp,
        path_lastools = opt$path_lastools,
        metadata = metadata,
        resolution = opt$resolution,
        n_cores = opt$n_cores,
        size_tile = opt$size_tile,
        size_buffer = opt$size_buffer,
        force.utm = opt$force_utm,
        remove.vlr = TRUE,
        remove.evlr = TRUE,
        type_architecture = "64",
        use.blast2dem = opt$use_blast2dem,
        patterns_skip = character(),
        cleanup = TRUE,
        retile = "include.adjacents",
        by_file = TRUE,
        force.recompute = isTRUE(opt$force),
        print.summary_job = FALSE,
        logfile = logfile
      ),
      log_file = pipe_log,
      debug = isTRUE(opt$debug)
    ),
    error = function(e) e
  )
  minutos <- as.numeric(difftime(Sys.time(), t0, units = "mins"))
  say(sprintf("  [3/4] Pipeline terminou em %s", format_dhm(minutos)))
  kill_stray_lastools()
  unlink(dest)
  detalhe <- issue_text(logfile)
  finish_fail <- function(erro) {
    if (dir.exists(out_staging)) unlink(out_staging, recursive = TRUE, force = TRUE)
    if (nzchar(detalhe)) erro <- paste0(erro, " | ", detalhe)
    if (nzchar(logfile)) erro <- paste0(erro, " | log: ", logfile)
    if (!isTRUE(opt$debug) && file.exists(pipe_log)) {
      erro <- paste0(erro, " | pipeline_log: ", pipe_log)
    }
    list(ok = FALSE, erro = clip_err(erro, 1200), minutos = minutos, pasta_saida = "")
  }
  if (inherits(status, "error")) {
    erro <- clip_err(conditionMessage(status), 1200)
    check <- tile_success(out_staging)
    if (!check$ok && nzchar(check$erro)) erro <- paste0(erro, " | ", check$erro)
    return(finish_fail(erro))
  }
  check <- tile_success(out_staging)
  if (!check$ok) {
    return(finish_fail(check$erro))
  }
  say("  [4/4] Promovendo para processed/", zone, "/", stem, "...")
  if (!promote_tile_dir(out_staging, out_final)) {
    return(finish_fail(paste0("tile ok no staging mas falhou ao promover para processed/", zone)))
  }
  pasta <- normalizePath(out_final, winslash = "/")
  list(ok = TRUE, erro = "", minutos = minutos, pasta_saida = pasta)
}

# ---------------------------------------------------------------------------
# Relatorio: identifica claramente o script _copc
# ---------------------------------------------------------------------------

.base_build_report <- build_report

build_report <- function(...) {
  linhas <- .base_build_report(...)
  sub(
    "`batch_geotrees_als_lastools\\.R`",
    paste0("`", COPC_SCRIPT_NAME, "`"),
    linhas
  )
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------

if (is_entry()) {
  code <- tryCatch(
    main(),
    geotrees_lock_busy = function(e) {
      cat("\n[ERRO] ", conditionMessage(e), "\n", sep = "")
      3L
    },
    error = function(e) {
      cat("\n[ERRO] ", conditionMessage(e), "\n", sep = "")
      2L
    }
  )
  quit(status = as.integer(code), save = "no")
}
