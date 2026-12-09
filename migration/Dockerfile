# Контейнер инструментов миграции: ora2pg (+ Oracle Instant Client и DBD::Oracle),
# pgloader (MySQL и FreeTDS для MS SQL), клиент psql 18, Python: генератор,
# единый загрузчик, валидатор.
FROM postgres:18

ENV DEBIAN_FRONTEND=noninteractive \
    ORACLE_HOME=/opt/oracle/instantclient \
    LD_LIBRARY_PATH=/opt/oracle/instantclient \
    PATH=/opt/oracle/instantclient:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
        ora2pg pgloader freetds-bin libdbd-pg-perl libdbi-perl \
        build-essential cpanminus libaio1t64 unzip wget ca-certificates gettext-base \
        python3 python3-pip python3-venv \
    && rm -rf /var/lib/apt/lists/*

# Oracle Instant Client (basic + sdk + sqlplus) — нужен ora2pg через DBD::Oracle
RUN mkdir -p /opt/oracle && cd /opt/oracle \
    && for p in basic sdk sqlplus; do \
         wget -q "https://download.oracle.com/otn_software/linux/instantclient/instantclient-${p}-linuxx64.zip" \
         && unzip -oq "instantclient-${p}-linuxx64.zip" && rm "instantclient-${p}-linuxx64.zip"; \
       done \
    && mv /opt/oracle/instantclient_* /opt/oracle/instantclient \
    && ln -sf /usr/lib/x86_64-linux-gnu/libaio.so.1t64 /usr/lib/x86_64-linux-gnu/libaio.so.1 \
    && cpanm --notest DBD::Oracle

RUN python3 -m venv /opt/venv && /opt/venv/bin/pip install --no-cache-dir \
        oracledb pymssql mysql-connector-python "psycopg[binary]"
ENV PATH=/opt/venv/bin:$PATH
