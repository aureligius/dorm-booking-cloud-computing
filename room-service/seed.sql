-- Sample catalog. INSERT IGNORE makes this safe to run on every start.

INSERT IGNORE INTO dorms (dorm_id, dorm_name, area) VALUES
    ('dorm-01', 'Wisma Pogung Asri',      'Pogung'),
    ('dorm-02', 'Kos Karangmalang Indah', 'Karangmalang'),
    ('dorm-03', 'Asrama Sendowo',         'Sendowo');

INSERT IGNORE INTO rooms (room_id, dorm_id, room_type, price_per_month, capacity) VALUES
    ('room-001', 'dorm-01', 'single', 1200000, 1),
    ('room-002', 'dorm-01', 'shared',  850000, 2),
    ('room-003', 'dorm-02', 'single', 1500000, 1),
    ('room-004', 'dorm-03', 'shared',  700000, 3);
