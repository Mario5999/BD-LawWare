FROM postgres:18-alpine

ENV POSTGRES_DB=lawware

COPY sql /opt/lawware/sql
COPY docker/init-lawware.sh /docker-entrypoint-initdb.d/01-init-lawware.sh

RUN sed -i 's/\r$//' /docker-entrypoint-initdb.d/01-init-lawware.sh \
    && chmod +x /docker-entrypoint-initdb.d/01-init-lawware.sh
