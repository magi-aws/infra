"""Create the database accounts and tables. Runs as the owner, once per release."""
import os

import psycopg

from postgres_setup import APP, ENGINE, setup

setup(psycopg.conninfo.make_conninfo(
    host=os.environ["DB_HOST"], dbname="generator", user=os.environ["DB_USER"], password=os.environ["DB_PASSWORD"],
    sslmode="verify-full", sslrootcert="/etc/ssl/certs/rds.pem"),
    {APP: os.environ["APP_PASSWORD"], ENGINE: os.environ["ENGINE_PASSWORD"]})
print("Database is ready.")
