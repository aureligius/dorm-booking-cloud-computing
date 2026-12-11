"""Small MySQL helper shared in shape by both services.

Connection settings come from environment variables, never from code:
  DB_HOST, DB_PORT (3306), DB_USER, DB_PASSWORD, DB_NAME,
  DB_SSL_CA  path to the Amazon RDS CA bundle; when set, the connection
             is encrypted (TLS) and the server certificate is verified.
"""
import os
import time

import pymysql
import pymysql.cursors

DB_NAME = os.environ.get("DB_NAME", "app")


def _settings(with_db=True):
    s = {
        "host": os.environ.get("DB_HOST", "localhost"),
        "port": int(os.environ.get("DB_PORT", "3306")),
        "user": os.environ.get("DB_USER", "admin"),
        "password": os.environ.get("DB_PASSWORD", ""),
        "cursorclass": pymysql.cursors.DictCursor,
        "connect_timeout": 3,
        "init_command": "SET time_zone = '+00:00'",
    }
    if with_db:
        s["database"] = DB_NAME
    ca = os.environ.get("DB_SSL_CA")
    if ca:
        s["ssl"] = {"ca": ca}
    return s


def connect():
    return pymysql.connect(**_settings())


def run_sql_file(cur, path):
    with open(path, encoding="utf-8") as f:
        text = "\n".join(l for l in f if not l.lstrip().startswith("--"))
    for stmt in text.split(";"):
        if stmt.strip():
            cur.execute(stmt)


def init(*sql_files, attempts=30):
    """Create the database and tables, retrying while the DB starts up."""
    for i in range(1, attempts + 1):
        try:
            conn = pymysql.connect(**_settings(with_db=False))
            break
        except pymysql.err.OperationalError as e:
            print(f"database not ready ({i}/{attempts}): {e}", flush=True)
            time.sleep(2)
    else:
        raise SystemExit("could not connect to the database")
    with conn:
        with conn.cursor() as cur:
            cur.execute(f"CREATE DATABASE IF NOT EXISTS `{DB_NAME}`")
            cur.execute(f"USE `{DB_NAME}`")
            for path in sql_files:
                run_sql_file(cur, path)
        conn.commit()
    print(f"database `{DB_NAME}` ready", flush=True)


def healthy():
    try:
        with connect() as conn, conn.cursor() as cur:
            cur.execute("SELECT 1")
        return True
    except pymysql.err.MySQLError:
        return False
