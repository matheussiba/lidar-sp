<p align="center">
  <img src="img/lidar-sp-logo.png" alt="LiDAR-SP" width="200">
</p>

<h1 align="center">LiDAR-SP</h1>

<p align="center">
  <img src="img/esalq-logo.png" alt="ESALQ/USP" height="96">
  &emsp;&emsp;
  <img src="img/igc-logo.png" alt="IGC-SP" height="84">
</p>

Repositório técnico compartilhado entre a **ESALQ/USP** e o **IGC-SP** para o processamento de dados LiDAR aplicados ao monitoramento florestal no Estado de São Paulo.

O projeto integra pesquisa científica e gestão pública em parceria com a **UFSCar** e a **SEMIL**, subsidiando o Plano de Ação Climática 2050 (**PAC2050**), o Plano Estadual de Adaptação e Resiliência Climática e o **Programa Refloresta-SP**.

## Processamento

O processamento por *tile* é baseado no fluxo **GeoTrees / Global Canopy Atlas** (Fischer et al., 2024), orquestrado em R com **LAStools** via `batch_geotrees_als_lastools.R` e `ALS_processing_helperfunctions_v.1.0.4.R`, com retomada automática, mapeamento de CRS pela articulação oficial do IGC (`EPSG:31982 → 32722` e `EPSG:31983 → 32723`) e registro espacial em GeoPackage.

## Produtos Gerados por Tile

Cada *tile* concluído é promovido para `out/processed/<utm>/<tile>/` (com `<utm>` = `22` ou `23`) contendo:

* **Modelos Digitais de Terreno (MDT):** `dtm.tif` (refinado para áreas íngremes), `dtm_lasdef.tif`, `dtm_lasfine.tif` e `dtm_supplied.tif`.
* **Modelos Digitais de Superfície (MDS):** `dsm_highest.tif`, `dsm_tin.tif` e `dsm_lspikefree.tif`.
* **Modelos de Altura do Dossel (MAD / CHM):** `chm_highest.tif`, `chm_tin.tif` e `chm_lspikefree.tif`.
* **Qualidade e Amostragem:** `pulsedensity.tif`, `pulsedensity_lastreturn.tif`, `pulsedensity_scanangle20.tif`, `pointdensity.tif`, `grounddensity.tif`, `scanangle_abs.tif` e `classifications.tif`.
* **Máscaras de Confiabilidade:** `mask_combined.tif` (nuvens, ausência de solo e densidade < 2 pts/m²), `mask_pd02.tif`, `mask_pd04.tif`, `mask_cloud.tif`, `mask_noground.tif`, `mask_unstabledtm.tif`, `mask_refined.tif` e `mask_potbuild.tif`.
* **Metadados e Vetores:** `outline_localCRS.fgb`, `outline_WGS84.fgb`, `summary_processing.csv` e arquivos `_INFO_*`.

## Estrutura do Repositório

```text
.
├── img/         # logos do README
├── docker/      # Dockerfile, compose e dependências do ambiente
├── scripts/     # batch_geotrees_als_lastools.R e ALS_processing_helperfunctions_v.1.0.4.R
├── data/        # .laz/.las locais (ignorado) e articulacao IGC
└── out/         # Produtos processados, registro GPKG, histórico e relatórios (ignorado no git)
```

## Docker

Na pasta do repositório:

```powershell
docker compose build
```

A primeira vez baixa o Debian, instala os pacotes e o LAStools. Nas seguintes, o Docker reaproveita o que não mudou. A imagem gerada é `lidar-sp:dev`.

```powershell
docker compose run --rm lidar
```

O prompt é o Linux do container, com `lascopy64`, `gdalinfo` e `python3`. `exit` volta ao Windows. `--rm` apaga o container ao sair. A imagem continua no disco.

```powershell
docker compose run --rm lidar lascopy64 -license
```

A licença é lida do `.env` (`LASTOOLS_LICENSE_DATE`, `LASTOOLS_LICENSE_HOLDER`, `LASTOOLS_LICENSE_CODE`). Esse arquivo não entra no git.

Para processar, com o Docker Desktop aberto, na pasta do repositório:

```powershell
docker compose run --rm lidar Rscript /work/scripts/batch_geotrees_als_lastools.R
```

O script lê o `.env`. Nuvem em `/work/data` (no Windows, a pasta `data/` do repositório). Saída em `/work/out`. LAStools em `/opt/LAStools/bin`. A articulação é `data/articulacao_igc_sp/articulacao-igc-merged-spatialindex-sirgas2000.gpkg`.

* **LAZ_DIR** pasta das nuvens. **OUT_DIR** pasta dos produtos. **PATH_LASTOOLS** pasta `bin` do LAStools.
* **BLOCO** vazio processa a pasta inteira. Um código, por exemplo `EF_19`, filtra a articulação. Vários separados por vírgula.
* **ARTICULACAO** caminho do GeoPackage. Vazio usa o arquivo do repositório.
* **N_CORES** núcleos. **LIMIT** vazio ou `0` processa todos os tiles novos; `1` processa só um.
* **MAX_HOURS** vazio não tem limite. Um número para entre um tile e outro depois dessas horas.
* **DEBUG** `false` mostra só o andamento. `true` liga o detalhe do pipeline, tile a tile.
* **OUT_SP** `true` faz São Paulo primeiro e depois o que está fora. `false` faz só o que está dentro de São Paulo.
* **SKIP_HOLES** `20` pula o tile se o buraco interior passa de 20 ha. Vazio desliga essa checagem.
* **DELETE_LAZ_ON_OK** `true` apaga o `.laz` em `LAZ_DIR` quando o tile fecha bem. `false` mantém o arquivo.
* **ALS_API_URL** e **ALS_REPORT_EVERY** vão com o **ALS_MACHINE_TOKEN**. Token vazio deixa a API desligada. `ALS_REPORT_EVERY=5` envia o relatório a cada 5 tiles.

