FROM debian:trixie-slim

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_BREAK_SYSTEM_PACKAGES=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PATH="/opt/LAStools/bin:${PATH}" \
    LD_LIBRARY_PATH="/opt/LAStools/bin/lib:/opt/LAStools/bin" \
    LAStoolsLicenseFile=/opt/LAStools/bin/lastoolslicense.txt

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        python3 \
        python3-pip \
        python3-gdal \
        gdal-bin \
        ca-certificates \
        curl \
        libstdc++6 \
        libgomp1 \
        r-base \
        r-base-dev \
        g++ \
        make \
        libudunits2-dev \
        libgdal-dev \
        libgeos-dev \
        libproj-dev \
        r-cran-data.table \
        r-cran-terra \
        r-cran-sf \
        r-cran-igraph \
        r-cran-hmisc \
        r-cran-viridislite \
        r-cran-dbi \
        r-cran-rsqlite \
        r-cran-future \
        r-cran-sp \
        r-cran-raster \
        r-cran-units \
        r-cran-rstudioapi \
        r-cran-jsonlite \
        r-cran-curl \
        r-cran-rcpp \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /tmp/LAStools.tar.gz https://downloads.rapidlasso.de/LAStools.tar.gz \
    && mkdir -p /opt/LAStools \
    && tar -xzf /tmp/LAStools.tar.gz -C /opt/LAStools \
    && rm /tmp/LAStools.tar.gz

COPY requirements.txt /tmp/requirements.txt
RUN pip3 install --no-cache-dir -r /tmp/requirements.txt \
    && Rscript -e 'options(Ncpus = parallel::detectCores(), repos = c(CRAN = "https://cloud.r-project.org")); install.packages("lidR"); install.packages("lasR", repos = c("https://r-lidar.r-universe.dev", "https://cloud.r-project.org"))'

COPY entrypoint.sh /entrypoint.sh
RUN sed -i 's/\r$//' /entrypoint.sh && chmod +x /entrypoint.sh

WORKDIR /work
ENTRYPOINT ["/entrypoint.sh"]
CMD ["bash"]
