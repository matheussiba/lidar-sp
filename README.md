<p align="center">
  <img src="lidar-sp-logo.png" alt="LiDAR-SP" width="200">
</p>

<h1 align="center">LiDAR-SP</h1>

<p align="center">
  <img src="esalq-logo.png" alt="ESALQ/USP" height="96">
  &emsp;&emsp;
  <img src="igc-logo.png" alt="IGC-SP" height="84">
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
├── docker/      # Dockerfile, compose e dependências do ambiente
├── scripts/     # batch_geotrees_als_lastools.R e ALS_processing_helperfunctions_v.1.0.4.R
├── data/        # Nuvens de pontos (.laz/.las) e articulação IGC (ignorado no git)
└── out/         # Produtos processados, registro GPKG, histórico e relatórios (ignorado no git)
