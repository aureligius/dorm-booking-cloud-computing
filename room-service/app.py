"""room-service: read-only catalog of dorm rooms near campus.

Runs on port 8081. Data lives in its own MySQL database (Amazon RDS):
tables `dorms` and `rooms` (see schema.sql).

Endpoints
  GET /health                         -> 200 ok | 503 database unreachable
  GET /dorms                          -> list dorms
  GET /rooms?area=..&maxPrice=..      -> list rooms (optional filters)
  GET /rooms/{roomId}                 -> one room, 404 if unknown
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

import pymysql

import db

PORT = int(os.environ.get("PORT", "8081"))
HERE = os.path.dirname(os.path.abspath(__file__))

ROOM_SELECT = """
    SELECT r.room_id AS roomId, d.dorm_id AS dormId, d.dorm_name AS dormName,
           d.area, r.room_type AS roomType, r.price_per_month AS pricePerMonth,
           r.capacity
    FROM rooms r JOIN dorms d ON d.dorm_id = r.dorm_id
"""


def query(sql, args=()):
    with db.connect() as conn, conn.cursor() as cur:
        cur.execute(sql, args)
        return cur.fetchall()


class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        try:
            self._route()
        except pymysql.err.MySQLError as e:
            print(f"database error: {e}", flush=True)
            self._send(503, {"error": "database unavailable"})

    def _route(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]

        if parts == ["health"]:
            if db.healthy():
                return self._send(200, {"status": "ok", "service": "room-service", "database": "up"})
            return self._send(503, {"status": "error", "service": "room-service", "database": "down"})

        if parts == ["dorms"]:
            return self._send(200, query(
                "SELECT dorm_id AS dormId, dorm_name AS dormName, area FROM dorms ORDER BY dorm_id"))

        if parts == ["rooms"]:
            q = parse_qs(url.query)
            where, args = [], []
            if "area" in q:
                where.append("LOWER(d.area) = LOWER(%s)")
                args.append(q["area"][0])
            if "maxPrice" in q:
                try:
                    args.append(int(q["maxPrice"][0]))
                except ValueError:
                    return self._send(400, {"error": "maxPrice must be an integer"})
                where.append("r.price_per_month <= %s")
            sql = ROOM_SELECT + (" WHERE " + " AND ".join(where) if where else "") + " ORDER BY r.room_id"
            return self._send(200, query(sql, args))

        if len(parts) == 2 and parts[0] == "rooms":
            rows = query(ROOM_SELECT + " WHERE r.room_id = %s", (parts[1],))
            if not rows:
                return self._send(404, {"error": "room not found"})
            return self._send(200, rows[0])

        return self._send(404, {"error": "route not found"})


if __name__ == "__main__":
    db.init(os.path.join(HERE, "schema.sql"), os.path.join(HERE, "seed.sql"))
    print(f"room-service listening on :{PORT}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
