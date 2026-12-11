-- booking-service database (bookingdb). Owned only by booking-service.
-- 3NF: student details are stored once in `students`; a booking points to
-- its student with a foreign key. Derived values (check-out date, total
-- price, dorm name) are NOT stored; they are computed or looked up.
--
-- bookings.room_id refers to rooms in room-service's own database
-- (database-per-service), so it is checked through the room-service API
-- instead of a cross-database foreign key.

CREATE TABLE IF NOT EXISTS students (
    student_id     VARCHAR(20)  NOT NULL PRIMARY KEY,
    student_name   VARCHAR(100) NOT NULL,
    student_email  VARCHAR(255) NOT NULL,
    CONSTRAINT uq_students_email UNIQUE (student_email)
);

CREATE TABLE IF NOT EXISTS bookings (
    booking_id       VARCHAR(20)      NOT NULL PRIMARY KEY,
    student_id       VARCHAR(20)      NOT NULL,
    room_id          VARCHAR(20)      NOT NULL,
    check_in_date    DATE             NOT NULL,
    duration_months  TINYINT UNSIGNED NOT NULL CHECK (duration_months BETWEEN 1 AND 12),
    -- Price agreed when booking. A historical fact, not a copy: the room's
    -- current price may change later without changing this booking.
    price_per_month  INT UNSIGNED     NOT NULL,
    status           ENUM('PENDING', 'CONFIRMED', 'CANCELLED') NOT NULL DEFAULT 'PENDING',
    created_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at       DATETIME         NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
    INDEX idx_bookings_room (room_id),
    CONSTRAINT fk_bookings_student FOREIGN KEY (student_id) REFERENCES students (student_id)
);
