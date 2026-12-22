"""A small equipment register: which laptop or phone is with whom."""

import os

import psycopg
from flask import Flask, jsonify, request
from psycopg.rows import dict_row

app = Flask(__name__)


def db():
    return psycopg.connect(os.environ["DATABASE_URL"], connect_timeout=3, row_factory=dict_row)


@app.get("/health")
def health():
    try:
        with db() as conn:
            count = conn.execute("SELECT count(*) AS n FROM items").fetchone()["n"]
    except psycopg.Error:
        app.logger.exception("health check could not read the database")
        return jsonify(status="failed", database="unreachable"), 503
    return jsonify(status="ok", database="ok", items=count)


@app.get("/items")
def list_items():
    with db() as conn:
        return jsonify(conn.execute("SELECT serial, name, assigned_to, added_at FROM items ORDER BY serial").fetchall())


@app.post("/items")
def add_item():
    data = request.get_json(silent=True)
    data = data if isinstance(data, dict) else {}
    values = {k: str(data.get(k) or "").strip() for k in ("serial", "name", "assigned_to")}
    if not values["serial"] or not values["name"]:
        return jsonify(error="serial and name are required"), 422
    try:
        with db() as conn:
            conn.execute("INSERT INTO items (serial, name, assigned_to) VALUES (%(serial)s, %(name)s, NULLIF(%(assigned_to)s, ''))", values)
    except psycopg.errors.UniqueViolation:
        return jsonify(error="that serial is already registered"), 409
    return jsonify(values), 201
