-- room-service database (roomdb). Owned only by room-service.
-- 3NF: dorm details (name, area) are stored once in `dorms`;
-- each room points to its dorm with a foreign key.

CREATE TABLE IF NOT EXISTS dorms (
    dorm_id    VARCHAR(20)  NOT NULL PRIMARY KEY,
    dorm_name  VARCHAR(100) NOT NULL,
    area       VARCHAR(50)  NOT NULL
);

CREATE TABLE IF NOT EXISTS rooms (
    room_id          VARCHAR(20)               NOT NULL PRIMARY KEY,
    dorm_id          VARCHAR(20)               NOT NULL,
    room_type        ENUM('single', 'shared')  NOT NULL,
    price_per_month  INT UNSIGNED              NOT NULL,
    capacity         TINYINT UNSIGNED          NOT NULL CHECK (capacity > 0),
    CONSTRAINT fk_rooms_dorm FOREIGN KEY (dorm_id) REFERENCES dorms (dorm_id)
);
