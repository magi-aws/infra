# Adds what the servers need to the images built from the app and engine repositories.
ARG BACKEND
ARG ENGINE

FROM ${BACKEND} AS backend
USER root
COPY rds.pem /etc/ssl/certs/rds.pem
RUN chmod 444 /etc/ssl/certs/rds.pem
USER magi

FROM ${ENGINE} AS engine
USER root
COPY rds.pem /etc/ssl/certs/rds.pem
RUN chmod 444 /etc/ssl/certs/rds.pem && \
    pip install --no-cache-dir cfn-lint==1.64.0 awscli && \
    install -d -o magi -g magi /opt/engine/.iac-agent
USER magi

FROM engine AS setup
USER root
COPY app/backend /opt/backend
RUN pip install --no-cache-dir '/opt/backend[postgres]'
COPY app/scripts/postgres_setup.py setup_database.py /opt/setup/
USER magi
WORKDIR /opt/setup
CMD ["python", "setup_database.py"]
