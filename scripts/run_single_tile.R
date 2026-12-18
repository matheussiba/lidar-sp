# GeoTrees ALS (LAStools + COPC) — execucao unitaria de 1 tile
#
# Wrapper fino para integracao com orquestradores externos (ex.: Celery + Redis).
# Reaproveita as funcoes de batch_geotrees_als_lastools_copc.R e o motor cientifico
# ALS_processing_helperfunctions_v.1.0.4.R, mas remove tudo que impede execucao
# paralela e isolada por worker:
#   - sem lock global em OUT_DIR (.geotrees_als_lastools.lock)
#   - sem GPKG de articulacao/registro (CRS e metadados chegam por argumento)
#   - sem varredura de pasta e sem client leucaena.earth
#   - sem taskkill global (kill_stray_lastools)
#   - sem apagar o arquivo de entrada (.laz/.las/.copc.laz)
#   - with_recommendations = FALSE (remove pausa fixa de 10s)
#   - staging/tmp/logs/terra isolados dentro de --work-dir (NVMe local)
#
# Codigos de saida:
#   0 = sucesso (produto promovido em <work-dir>/out/<utm>/<tile>)
#   1 = falha no processamento ou validacao
#   2 = erro de argumentos ou ambiente/pacotes ausentes
#   4 = pulado por SKIP_HOLES (buraco interior >= limite)
#
# Uso:
#   Rscript scripts/run_single_tile.R \
#     --input "\\\\servidor\\pasta\\SF-23-Y-C-I-1-NO-A.copc.laz" \
#     --epsg 31983 \
#     --work-dir "C:\\tmp_geotrees\\<task_id>" \
#     --path-lastools "C:\\LAStools\\bin" \
#     --n-cores 16 \
#     --skip-holes 20

VERSION_SINGLE <- "1.0.0-single"

REQUIRED_PKGS <- c(
  "data.table", "terra", "sf", "igraph", "Hmisc", "viridisLite",
  "lidR", "lasR", "future", "sp", "raster", "jsonlite"
)

emit_stage <- function(stage, detail = "") {
  if (nzchar(detail)) {
    cat(sprintf("[STAGE] %s | %s\n", stage, detail))
  } else {
    cat(sprintf("[STAGE] %s\n", stage))
  }
  flush.console()
}

single_this_dir <- function() {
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

single_help <- function() {
  c(
    "run_single_tile.R — GeoTrees ALS (LAStools/COPC) para 1 unico tile",
    "",
    "Obrigatorios:",
    "  --input PATH            Caminho do .copc.laz, .copc.las, .laz ou .las",
    "  --epsg CODE             EPSG de entrada/proc: 31982, 31983, 32722 ou 32723",
    "  --work-dir DIR          Diretorio local exclusivo da execucao (ex.: C:/tmp_geotrees/<id>)",
    "",
    "Opcionais:",
    "  --tile-id ID            Identificador da folha (padrao: nome do arquivo sem extensao)",
    "  --path-lastools DIR     Pasta bin do LAStools (padrao: env PATH_LASTOOLS ou C:/LAStools/bin)",
    "  --n-cores N             Nucleos fisicos (padrao: env N_CORES ou nucleos - 2)",
    "  --resolution M          Resolucao dos rasters em metros (padrao: 1)",
    "  --size-tile M           Tamanho do sub-tile interno em metros (padrao: 250)",
    "  --size-buffer M         Buffer interno do retile em metros (padrao: 50)",
    "  --skip-holes HA         Pula se buraco interior >= HA ha (vazio/0 = desligado)",
    "  --copc-hole-points N    Pontos lidos da octree COPC no SKIP_HOLES (padrao: 250000)",
    "  --copc-stage-format FMT Formato de staging COPC: 'laz' (padrao) ou 'las'",
    "  --use-blast             Ativa use.blast2dem (padrao: desligado)",
    "  --name-job NOME         Nome do job (padrao: igc_esalq)",
    "  --dataset NOME          Campo metadata.dataset (padrao: IGC_SP)",
    "  --site NOME             Campo metadata.site (padrao: tile_id)",
    "  --source TEXTO          Campo metadata.source (padrao: IGC-SP / ESALQ-USP)",
    "  --contact TEXTO         Campo metadata.contact",
    "  --notes TEXTO           Campo metadata.notes",
    "  --acq-mindt DD/MM/YYYY  Data minima de aquisicao (opcional)",
    "  --acq-maxdt DD/MM/YYYY  Data maxima de aquisicao (opcional)",
    "  --debug                 Mostra saida completa do pipeline no stdout",
    "  -h, --help              Mostra esta ajuda"
  )
}

resolve_epsg_proc <- function(epsg_in) {
  e <- suppressWarnings(as.integer(epsg_in))
  if (length(e) != 1L || is.na(e)) return(NA_integer_)
  if (e %in% c(32722L, 32723L)) return(e)
  if (e == 31982L) return(32722L)
  if (e == 31983L) return(32723L)
  NA_integer_
}

parse_single_cli <- function(argv) {
  default_lt <- trimws(Sys.getenv("PATH_LASTOOLS", ""))
  if (!nzchar(default_lt)) {
    default_lt <- if (identical(.Platform$OS.type, "windows")) "C:/LAStools/bin" else "/opt/LAStools/bin"
  }

  opt <- list(
    input = "",
    epsg = NA_integer_,
    work_dir = "",
    tile_id = "",
    path_lastools = default_lt,
    n_cores = NA_integer_,
    resolution = 1,
    size_tile = 250,
    size_buffer = 50,
    skip_holes = NA_real_,
    copc_hole_points = 250000L,
    copc_stage_format = "laz",
    use_blast2dem = FALSE,
    name_job = "igc_esalq",
    dataset = "IGC_SP",
    site = "",
    source = "IGC-SP / ESALQ-USP",
    contact = "",
    notes = "Processamento ALS IGC-SP via pipeline GeoTrees/LAStools; CRS mapeado para WGS84 UTM",
    acq_mindt = "",
    acq_maxdt = "",
    debug = FALSE,
    help = FALSE
  )

  i <- 1L
  n <- length(argv)
  next_val <- function(flag) {
    if (i >= n) stop("Faltou valor para ", flag, call. = FALSE)
    argv[[i + 1L]]
  }

  while (i <= n) {
    a <- argv[[i]]
    if (a %in% c("-h", "--help")) {
      opt$help <- TRUE
      i <- i + 1L
    } else if (a == "--debug") {
      opt$debug <- TRUE
      i <- i + 1L
    } else if (a == "--use-blast") {
      opt$use_blast2dem <- TRUE
      i <- i + 1L
    } else if (a == "--input") {
      opt$input <- next_val(a); i <- i + 2L
    } else if (a == "--epsg") {
      opt$epsg <- suppressWarnings(as.integer(next_val(a))); i <- i + 2L
    } else if (a == "--work-dir") {
      opt$work_dir <- next_val(a); i <- i + 2L
    } else if (a == "--tile-id") {
      opt$tile_id <- next_val(a); i <- i + 2L
    } else if (a == "--path-lastools") {
      opt$path_lastools <- next_val(a); i <- i + 2L
    } else if (a == "--n-cores") {
      opt$n_cores <- suppressWarnings(as.integer(next_val(a))); i <- i + 2L
    } else if (a == "--resolution") {
      opt$resolution <- suppressWarnings(as.numeric(next_val(a))); i <- i + 2L
    } else if (a == "--size-tile") {
      opt$size_tile <- suppressWarnings(as.numeric(next_val(a))); i <- i + 2L
    } else if (a == "--size-buffer") {
      opt$size_buffer <- suppressWarnings(as.numeric(next_val(a))); i <- i + 2L
    } else if (a == "--skip-holes") {
      v <- trimws(next_val(a)); i <- i + 2L
      if (!nzchar(v) || tolower(v) %in% c("0", "na", "none", "off", "false", "nao", "no")) {
        opt$skip_holes <- NA_real_
      } else {
        opt$skip_holes <- suppressWarnings(as.numeric(v))
      }
    } else if (a == "--copc-hole-points") {
      opt$copc_hole_points <- suppressWarnings(as.integer(next_val(a))); i <- i + 2L
    } else if (a == "--copc-stage-format") {
      opt$copc_stage_format <- tolower(trimws(next_val(a))); i <- i + 2L
    } else if (a == "--name-job") {
      opt$name_job <- next_val(a); i <- i + 2L
    } else if (a == "--dataset") {
      opt$dataset <- next_val(a); i <- i + 2L
    } else if (a == "--site") {
      opt$site <- next_val(a); i <- i + 2L
    } else if (a == "--source") {
      opt$source <- next_val(a); i <- i + 2L
    } else if (a == "--contact") {
      opt$contact <- next_val(a); i <- i + 2L
    } else if (a == "--notes") {
      opt$notes <- next_val(a); i <- i + 2L
    } else if (a == "--acq-mindt") {
      opt$acq_mindt <- next_val(a); i <- i + 2L
    } else if (a == "--acq-maxdt") {
      opt$acq_maxdt <- next_val(a); i <- i + 2L
    } else {
      stop("Argumento desconhecido: ", a, "\nUse --help para ver as opcoes.", call. = FALSE)
    }
  }

  opt$path_lastools <- sub("/+$", "", gsub("\\\\", "/", trimws(opt$path_lastools)))
  opt$work_dir <- sub("/+$", "", gsub("\\\\", "/", trimws(opt$work_dir)))
  opt
}

check_required_packages <- function() {
  miss <- REQUIRED_PKGS[!vapply(REQUIRED_PKGS, requireNamespace, logical(1), quietly = TRUE)]
  if (length(miss)) {
    stop(
      "Pacotes R ausentes: ", paste(miss, collapse = ", "),
      ". Execute o script de instalacao do ambiente ESALQ antes de rodar o worker.",
      call. = FALSE
    )
  }
}

build_metadata <- function(opt, tile_id, epsg_proc) {
  site_val <- if (nzchar(trimws(opt$site))) trimws(opt$site) else tile_id
  data.table::data.table(
    subfolder = ".",
    dataset = if (nzchar(trimws(opt$dataset))) trimws(opt$dataset) else "IGC_SP",
    site = site_val,
    source = if (nzchar(trimws(opt$source))) trimws(opt$source) else "IGC-SP / ESALQ-USP",
    citation = "",
    contact = trimws(opt$contact),
    access = "open",
    license = "",
    updated = format(Sys.Date(), "%d/%m/%Y"),
    id_orig = tile_id,
    acq_type = "ALS",
    acq_crs = paste0("overwrite.with:EPSG:", epsg_proc),
    acq_units = "m",
    acq_mindt = trimws(opt$acq_mindt),
    acq_maxdt = trimws(opt$acq_maxdt),
    acq_system = "",
    acq_AGL = NA_real_,
    acq_swath = NA_real_,
    notes = trimws(opt$notes),
    issues = ""
  )
}

write_result_json <- function(work_dir, payload) {
  txt <- jsonlite::toJSON(payload, auto_unbox = TRUE, null = "null", digits = NA, pretty = TRUE)
  if (nzchar(work_dir) && dir.exists(work_dir)) {
    try(writeLines(txt, file.path(work_dir, "result.json"), useBytes = TRUE), silent = TRUE)
  }
  cat("__RESULT_JSON_START__\n")
  cat(txt, "\n")
  cat("__RESULT_JSON_END__\n")
  flush.console()
}

main_single <- function() {
  opt <- parse_single_cli(commandArgs(trailingOnly = TRUE))
  if (isTRUE(opt$help)) {
    cat(paste(single_help(), collapse = "\n"), "\n")
    return(0L)
  }

  if (!nzchar(trimws(opt$input))) stop("Informe --input.", call. = FALSE)
  if (!nzchar(trimws(opt$work_dir))) stop("Informe --work-dir.", call. = FALSE)

  epsg_proc <- resolve_epsg_proc(opt$epsg)
  if (is.na(epsg_proc)) {
    stop(
      "EPSG invalido: ", as.character(opt$epsg),
      ". Valores aceitos: 31982, 31983, 32722 ou 32723.",
      call. = FALSE
    )
  }
  if (!opt$copc_stage_format %in% c("laz", "las")) {
    stop("--copc-stage-format deve ser 'laz' ou 'las'.", call. = FALSE)
  }
  if (is.na(opt$resolution) || opt$resolution <= 0 ||
      is.na(opt$size_tile) || opt$size_tile <= 0 ||
      is.na(opt$size_buffer) || opt$size_buffer < 0) {
    stop("--resolution, --size-tile e --size-buffer invalidos.", call. = FALSE)
  }
  if (is.na(opt$copc_hole_points) || opt$copc_hole_points < 1000L) {
    stop("--copc-hole-points precisa ser >= 1000.", call. = FALSE)
  }
  if (!is.na(opt$skip_holes) && (!is.finite(opt$skip_holes) || opt$skip_holes <= 0)) {
    opt$skip_holes <- NA_real_
  }

  check_required_packages()

  if (.Platform$OS.type == "windows") {
    try(suppressWarnings(Sys.setlocale("LC_CTYPE", ".UTF-8")), silent = TRUE)
  }
  options(warn = 1, sf_use_s2 = FALSE, geotrees.debug = isTRUE(opt$debug))

  if (!file.exists(opt$input)) {
    stop("Arquivo de entrada nao encontrado: ", opt$input, call. = FALSE)
  }
  if (!dir.exists(opt$path_lastools)) {
    stop("Pasta do LAStools nao encontrada: ", opt$path_lastools, call. = FALSE)
  }

  dir_script <- single_this_dir()
  copc_script <- file.path(dir_script, "batch_geotrees_als_lastools_copc.R")
  helper_script <- file.path(dir_script, "ALS_processing_helperfunctions_v.1.0.4.R")
  if (!file.exists(copc_script)) stop("Script nao encontrado: ", copc_script, call. = FALSE)
  if (!file.exists(helper_script)) stop("Helper nao encontrado: ", helper_script, call. = FALSE)

  emit_stage("preparando", paste0("versao=", VERSION_SINGLE))
  suppressPackageStartupMessages(library(data.table))
  # Carrega funcoes utilitarias e suporte COPC sem acionar main() (protegido por is_entry()).
  source(copc_script, local = FALSE)

  # Evita que terra/R usem o Temp global do usuario.
  dir.create(opt$work_dir, recursive = TRUE, showWarnings = FALSE)
  work_norm <- normalizePath(opt$work_dir, winslash = "/", mustWork = TRUE)
  inbox <- file.path(work_norm, "_inbox")
  tmp_dir <- file.path(work_norm, "tmp")
  tmp_terra <- file.path(work_norm, "tmp_terra")
  staging_root <- file.path(work_norm, "_staging")
  logs_dir <- file.path(work_norm, "logs")
  out_root <- file.path(work_norm, "out")
  for (d in c(inbox, tmp_dir, tmp_terra, staging_root, logs_dir, out_root)) {
    dir.create(d, recursive = TRUE, showWarnings = FALSE)
  }
  Sys.setenv(
    TMPDIR = tmp_terra,
    TEMP = tmp_terra,
    TMP = tmp_terra,
    OPENBLAS_NUM_THREADS = "1",
    OMP_NUM_THREADS = "1",
    MKL_NUM_THREADS = "1",
    VECLIB_MAXIMUM_THREADS = "1",
    NUMEXPR_NUM_THREADS = "1"
  )

  # Resolve numero de nucleos (CLI -> env N_CORES -> nucleos fisicos - 2).
  if (is.na(opt$n_cores)) {
    env_nc <- trimws(Sys.getenv("N_CORES", ""))
    if (nzchar(env_nc)) opt$n_cores <- suppressWarnings(as.integer(env_nc))
  }
  opt$n_cores <- resolve_cores(opt$n_cores)
  if (is.na(opt$n_cores) || opt$n_cores < 1L) opt$n_cores <- 1L

  src <- opt$input
  base_name <- basename(src)
  tile_id <- if (nzchar(trimws(opt$tile_id))) {
    toupper(trimws(opt$tile_id))
  } else {
    toupper(strip_lidar_ext(base_name))
  }
  zone <- utm_zone_folder(epsg_proc)
  out_final <- file.path(out_root, zone, tile_id)

  logfile <- file.path(logs_dir, paste0(tile_id, "_issues.csv"))
  pipe_log <- file.path(logs_dir, paste0(tile_id, "_pipeline.log"))

  base_payload <- function(ok, skipped = FALSE, skip_reason = "", minutos = 0, erro = "", output_dir = "") {
    list(
      ok = isTRUE(ok),
      skipped = isTRUE(skipped),
      skip_reason = if (nzchar(skip_reason)) skip_reason else NULL,
      tile_id = tile_id,
      utm = zone,
      epsg_in = as.integer(opt$epsg),
      epsg_proc = as.integer(epsg_proc),
      n_cores = as.integer(opt$n_cores),
      minutos = round(as.numeric(minutos), 3),
      output_dir = if (nzchar(output_dir)) output_dir else NULL,
      erro = if (nzchar(erro)) erro else NULL,
      pipe_log = pipe_log,
      issues_log = logfile,
      version = VERSION_SINGLE
    )
  }

  # 1. Pre-checagem opcional de buracos (SKIP_HOLES)
  if (!is.na(opt$skip_holes)) {
    emit_stage("skip_holes", sprintf("checando %s (limite %.1f ha)", tile_id, opt$skip_holes))
    hole_dec <- tile_skip_holes_decision(src, opt)
    if (isTRUE(hole_dec$skip)) {
      emit_stage("pulado", hole_dec$motivo)
      write_result_json(
        work_norm,
        base_payload(
          ok = FALSE,
          skipped = TRUE,
          skip_reason = hole_dec$motivo,
          minutos = hole_dec$elapsed_s / 60
        )
      )
      return(4L)
    }
    if (nzchar(hole_dec$erro)) {
      say("AVISO SKIP_HOLES: ", hole_dec$erro, " (seguindo processamento).")
    } else {
      say(sprintf("SKIP_HOLES ok (maior=%.2f ha, %.1fs).", hole_dec$largest_ha, hole_dec$elapsed_s))
    }
  }

  # 2. Carrega o pipeline oficial GeoTrees (inclui wrapper Windows seguro para cmd.exe)
  emit_stage("carregando_pipeline", basename(helper_script))
  source_helper(helper_script, debug = isTRUE(opt$debug))
  terra::terraOptions(tempdir = tmp_terra)

  # 3. Staging no NVMe local (le COPC da rede e grava LAZ/LAS padrao no _inbox)
  is_copc <- is_copc_path(base_name)
  ext <- tolower(tools::file_ext(base_name))
  type_file <- if (is_copc) {
    opt$copc_stage_format
  } else if (ext %in% c("laz", "las")) {
    ext
  } else {
    "laz"
  }

  emit_stage("staging", sprintf("preparando %s como %s em %s", base_name, toupper(type_file), inbox))
  dest <- link_into_inbox(src, inbox, type_file, path_lastools = opt$path_lastools)
  stem <- tools::file_path_sans_ext(basename(dest))
  out_staging <- file.path(staging_root, stem)

  # 4. Executa process.dataset com with_recommendations = FALSE (sem pausa de 10s)
  metadata <- build_metadata(opt, tile_id, epsg_proc)
  emit_stage(
    "processando",
    sprintf("tile=%s epsg=%d->%d cores=%d log=%s", tile_id, opt$epsg, epsg_proc, opt$n_cores, pipe_log)
  )
  t0 <- Sys.time()
  status <- tryCatch(
    with_pipeline_output(
      process.dataset(
        name_job = opt$name_job,
        type_file = type_file,
        dir_dataset = inbox,
        dir_processed = staging_root,
        tmpdir_processing = tmp_dir,
        path_lastools = opt$path_lastools,
        metadata = metadata,
        resolution = opt$resolution,
        n_cores = opt$n_cores,
        size_tile = opt$size_tile,
        size_buffer = opt$size_buffer,
        force.utm = "from_metadata",
        remove.vlr = TRUE,
        remove.evlr = TRUE,
        type_architecture = "64",
        use.blast2dem = isTRUE(opt$use_blast2dem),
        patterns_skip = character(),
        cleanup = TRUE,
        retile = "include.adjacents",
        by_file = TRUE,
        force.recompute = TRUE,
        print.summary_job = FALSE,
        logfile = logfile,
        with_recommendations = FALSE
      ),
      log_file = pipe_log,
      debug = isTRUE(opt$debug)
    ),
    error = function(e) e
  )
  minutos <- as.numeric(difftime(Sys.time(), t0, units = "mins"))

  # Remove apenas o arquivo de staging local (NUNCA o arquivo de entrada original).
  if (file.exists(dest)) try(unlink(dest, force = TRUE), silent = TRUE)

  # 5. Validacao rigida dos produtos gerados
  emit_stage("validando", sprintf("duracao=%.2f min", minutos))
  detalhe <- issue_text(logfile)
  build_err <- function(msg) {
    if (nzchar(detalhe)) msg <- paste0(msg, " | ", detalhe)
    clip_err(msg, 1500L)
  }

  if (inherits(status, "error")) {
    msg <- conditionMessage(status)
    chk <- tile_success(out_staging)
    if (!chk$ok && nzchar(chk$erro)) msg <- paste0(msg, " | ", chk$erro)
    write_result_json(work_norm, base_payload(ok = FALSE, minutos = minutos, erro = build_err(msg)))
    return(1L)
  }

  chk <- tile_success(out_staging)
  if (!chk$ok) {
    write_result_json(work_norm, base_payload(ok = FALSE, minutos = minutos, erro = build_err(chk$erro)))
    return(1L)
  }

  # 6. Promocao atomica dentro do work_dir local (<work_dir>/out/<utm>/<tile_id>)
  emit_stage("promovendo", sprintf("out/%s/%s", zone, tile_id))
  if (!promote_tile_dir(out_staging, out_final)) {
    write_result_json(
      work_norm,
      base_payload(ok = FALSE, minutos = minutos, erro = "Falha ao promover pasta do staging para out/<utm>/<tile>.")
    )
    return(1L)
  }

  final_norm <- normalizePath(out_final, winslash = "/", mustWork = TRUE)
  emit_stage("concluido", final_norm)
  write_result_json(work_norm, base_payload(ok = TRUE, minutos = minutos, output_dir = final_norm))
  0L
}

code <- tryCatch(
  main_single(),
  error = function(e) {
    cat("[ERRO] ", conditionMessage(e), "\n", sep = "")
    2L
  }
)
quit(status = as.integer(code), save = "no")
