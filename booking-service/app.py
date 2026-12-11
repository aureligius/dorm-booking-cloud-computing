"""booking-service: CRUD for the Booking entity.

Runs on port 8082. Data lives in its own MySQL database (Amazon RDS):
tables `students` and `bookings` (see schema.sql).

Before creating a booking it asks room-service for the room (does it exist?
what are its capacity and price?) and refuses the booking if the room is
already full for those dates. The capacity check runs under a database
lock (GET_LOCK per room), so it stays correct even with several
booking-service containers running at once.

Endpoints
  GET    /health                 -> 200 | 503 database unreachable
  POST   /bookings               create -> 201 | 400 | 404 room | 409 full | 503
  GET    /bookings               list   -> 200
  GET    /bookings/{bookingId}   read   -> 200 | 404
  PUT    /bookings/{bookingId}   update -> 200 | 400 | 404 | 409 | 503
  DELETE /bookings/{bookingId}   delete -> 204 | 404
  GET    /students/{studentId}   student with their bookings -> 200 | 404
"""
import json
import os
import urllib.error
import urllib.request
import uuid
from datetime import date, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pymysql

import db

PORT = int(os.environ.get("PORT", "8082"))
ROOM_SERVICE_URL = os.environ.get("ROOM_SERVICE_URL", "http://room-service:8081")
HERE = os.path.dirname(os.path.abspath(__file__))

STATUSES = {"PENDING", "CONFIRMED", "CANCELLED"}
ACTIVE = ("PENDING", "CONFIRMED")  # bookings that occupy a bed

BOOKING_SELECT = """
    SELECT b.booking_id AS bookingId, b.room_id AS roomId,
           s.student_id AS studentId, s.student_name AS studentName,
           s.student_email AS studentEmail,
           b.check_in_date AS checkInDate,
           DATE_ADD(b.check_in_date, INTERVAL b.duration_months MONTH) AS checkOutDate,
           b.duration_months AS durationMonths, b.price_per_month AS pricePerMonth,
           b.price_per_month * b.duration_months AS totalPrice,
           b.status, b.created_at AS createdAt, b.updated_at AS updatedAt
    FROM bookings b JOIN students s ON s.student_id = b.student_id
"""

# Active bookings of a room whose stay overlaps [checkIn, checkIn + months).
OVERLAP_COUNT = """
    SELECT COUNT(*) AS n FROM bookings
    WHERE room_id = %s AND status IN ('PENDING', 'CONFIRMED') AND booking_id <> %s
      AND check_in_date < DATE_ADD(%s, INTERVAL %s MONTH)
      AND DATE_ADD(check_in_date, INTERVAL duration_months MONTH) > %s
"""


class ApiError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code, self.message = code, message


def to_json(row):
    out = {}
    for k, v in row.items():
        if isinstance(v, datetime):
            v = v.strftime("%Y-%m-%dT%H:%M:%SZ")
        elif isinstance(v, date):
            v = v.isoformat()
        elif hasattr(v, "is_integer"):  # Decimal from SQL arithmetic
            v = int(v)
        out[k] = v
    student = {f: out.pop(f) for f in ("studentId", "studentName", "studentEmail")}
    out["student"] = student
    return out


def fetch_room(room_id):
    """Return the room from room-service, or raise ApiError 404 / 503."""
    try:
        with urllib.request.urlopen(f"{ROOM_SERVICE_URL}/rooms/{room_id}", timeout=3) as r:
            return json.loads(r.read())
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise ApiError(404, "room not found") from e
        raise ApiError(503, "room-service unavailable") from e
    except (urllib.error.URLError, TimeoutError, OSError) as e:
        raise ApiError(503, "room-service unavailable") from e


def valid_date(s):
    try:
        date.fromisoformat(s)
        return True
    except (TypeError, ValueError):
        return False


def valid_months(m):
    return isinstance(m, int) and not isinstance(m, bool) and 1 <= m <= 12


class RoomLock:
    """Database-wide lock for one room, shared by every booking-service copy."""

    def __init__(self, cur, room_id):
        self.cur, self.name = cur, f"dorm-booking:room:{room_id}"

    def __enter__(self):
        self.cur.execute("SELECT GET_LOCK(%s, 5) AS ok", (self.name,))
        if self.cur.fetchone()["ok"] != 1:
            raise ApiError(503, "room is busy, try again")

    def __exit__(self, *exc):
        self.cur.execute("SELECT RELEASE_LOCK(%s)", (self.name,))


def ensure_capacity(cur, room, booking_id, check_in, months):
    cur.execute(OVERLAP_COUNT, (room["roomId"], booking_id, check_in, months, check_in))
    if cur.fetchone()["n"] >= room["capacity"]:
        raise ApiError(409, "room is full for these dates")


def get_booking(cur, booking_id):
    cur.execute(BOOKING_SELECT + " WHERE b.booking_id = %s", (booking_id,))
    row = cur.fetchone()
    if row is None:
        raise ApiError(404, "booking not found")
    return to_json(row)


# ---------------------------------------------------------------- operations

def create_booking(body):
    missing = [f for f in ("roomId", "studentName", "studentEmail", "checkInDate") if not body.get(f)]
    if missing:
        raise ApiError(400, f"missing fields: {', '.join(missing)}")
    if not valid_date(body["checkInDate"]):
        raise ApiError(400, "checkInDate must be YYYY-MM-DD")
    months = body.get("durationMonths", 1)
    if not valid_months(months):
        raise ApiError(400, "durationMonths must be an integer 1-12")
    email = str(body["studentEmail"]).strip().lower()
    if "@" not in email:
        raise ApiError(400, "studentEmail is not valid")

    room = fetch_room(body["roomId"])
    booking_id = "bkg-" + uuid.uuid4().hex[:8]
    with db.connect() as conn, conn.cursor() as cur:
        with RoomLock(cur, room["roomId"]):
            ensure_capacity(cur, room, booking_id, body["checkInDate"], months)
            # One row per student: reuse the student if the email is known.
            cur.execute("SELECT student_id FROM students WHERE student_email = %s", (email,))
            row = cur.fetchone()
            if row:
                student_id = row["student_id"]
            else:
                student_id = "stu-" + uuid.uuid4().hex[:8]
                cur.execute("INSERT INTO students (student_id, student_name, student_email) "
                            "VALUES (%s, %s, %s)", (student_id, body["studentName"], email))
            cur.execute("INSERT INTO bookings (booking_id, student_id, room_id, check_in_date, "
                        "duration_months, price_per_month) VALUES (%s, %s, %s, %s, %s, %s)",
                        (booking_id, student_id, room["roomId"], body["checkInDate"], months,
                         room["pricePerMonth"]))
            conn.commit()
        return get_booking(cur, booking_id)


def update_booking(booking_id, body):
    allowed = {"status", "checkInDate", "durationMonths"}
    unknown = set(body) - allowed
    if unknown:
        raise ApiError(400, f"cannot update {', '.join(sorted(unknown))}; allowed: {', '.join(sorted(allowed))}")
    if "status" in body and body["status"] not in STATUSES:
        raise ApiError(400, f"status must be one of {sorted(STATUSES)}")
    if "checkInDate" in body and not valid_date(body["checkInDate"]):
        raise ApiError(400, "checkInDate must be YYYY-MM-DD")
    if "durationMonths" in body and not valid_months(body["durationMonths"]):
        raise ApiError(400, "durationMonths must be an integer 1-12")

    with db.connect() as conn, conn.cursor() as cur:
        current = get_booking(cur, booking_id)
        new = {
            "status": body.get("status", current["status"]),
            "checkInDate": body.get("checkInDate", current["checkInDate"]),
            "durationMonths": body.get("durationMonths", current["durationMonths"]),
        }
        # Re-check capacity if the booking will occupy a bed for (possibly) new dates.
        needs_check = new["status"] in ACTIVE and (
            current["status"] == "CANCELLED"
            or new["checkInDate"] != current["checkInDate"]
            or new["durationMonths"] != current["durationMonths"])
        if needs_check:
            room = fetch_room(current["roomId"])
            with RoomLock(cur, room["roomId"]):
                ensure_capacity(cur, room, booking_id, new["checkInDate"], new["durationMonths"])
                save(cur, booking_id, new)
                conn.commit()
        else:
            save(cur, booking_id, new)
            conn.commit()
        return get_booking(cur, booking_id)


def save(cur, booking_id, new):
    cur.execute("UPDATE bookings SET status = %s, check_in_date = %s, duration_months = %s "
                "WHERE booking_id = %s",
                (new["status"], new["checkInDate"], new["durationMonths"], booking_id))


def delete_booking(booking_id):
    with db.connect() as conn, conn.cursor() as cur:
        if cur.execute("DELETE FROM bookings WHERE booking_id = %s", (booking_id,)) == 0:
            raise ApiError(404, "booking not found")
        conn.commit()


def list_bookings():
    with db.connect() as conn, conn.cursor() as cur:
        cur.execute(BOOKING_SELECT + " ORDER BY b.created_at, b.booking_id")
        return [to_json(r) for r in cur.fetchall()]


def get_student(student_id):
    with db.connect() as conn, conn.cursor() as cur:
        cur.execute("SELECT student_id AS studentId, student_name AS studentName, "
                    "student_email AS studentEmail FROM students WHERE student_id = %s", (student_id,))
        student = cur.fetchone()
        if student is None:
            raise ApiError(404, "student not found")
        cur.execute(BOOKING_SELECT + " WHERE b.student_id = %s ORDER BY b.created_at", (student_id,))
        bookings = [to_json(r) for r in cur.fetchall()]
    for b in bookings:
        del b["student"]
    student["bookings"] = bookings
    return student


# ---------------------------------------------------------------- HTTP layer

class Handler(BaseHTTPRequestHandler):
    def _send(self, code, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        if body is not None:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _json(self):
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except json.JSONDecodeError:
            body = None
        if not isinstance(body, dict):
            raise ApiError(400, "invalid JSON")
        return body

    def _handle(self, method):
        parts = [p for p in self.path.split("?")[0].split("/") if p]
        try:
            if method == "GET" and parts == ["health"]:
                ok = db.healthy()
                return self._send(200 if ok else 503, {
                    "status": "ok" if ok else "error", "service": "booking-service",
                    "database": "up" if ok else "down"})
            if parts == ["bookings"]:
                if method == "GET":
                    return self._send(200, list_bookings())
                if method == "POST":
                    return self._send(201, create_booking(self._json()))
            if len(parts) == 2 and parts[0] == "bookings":
                if method == "GET":
                    with db.connect() as conn, conn.cursor() as cur:
                        return self._send(200, get_booking(cur, parts[1]))
                if method == "PUT":
                    return self._send(200, update_booking(parts[1], self._json()))
                if method == "DELETE":
                    delete_booking(parts[1])
                    return self._send(204)
            if method == "GET" and len(parts) == 2 and parts[0] == "students":
                return self._send(200, get_student(parts[1]))
            return self._send(404, {"error": "route not found"})
        except ApiError as e:
            return self._send(e.code, {"error": e.message})
        except pymysql.err.MySQLError as e:
            print(f"database error: {e}", flush=True)
            return self._send(503, {"error": "database unavailable"})

    def do_GET(self):
        self._handle("GET")

    def do_POST(self):
        self._handle("POST")

    def do_PUT(self):
        self._handle("PUT")

    def do_DELETE(self):
        self._handle("DELETE")


if __name__ == "__main__":
    db.init(os.path.join(HERE, "schema.sql"))
    print(f"booking-service listening on :{PORT} (room-service at {ROOM_SERVICE_URL})", flush=True)
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
