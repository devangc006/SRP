-- ==============================================================================
-- Migration 002: Kochi City Police Zones, Stations, Beats & Initial Positions
-- ==============================================================================

INSERT INTO zones (id, name, boundary) VALUES
(
    'ZONE-WEST',
    'West Kochi (Fort Kochi / Mattancherry / Harbour / Thoppumpady)',
    ST_GeogFromText('SRID=4326;POLYGON((76.220 9.915, 76.280 9.915, 76.280 9.978, 76.220 9.978, 76.220 9.915))')
),
(
    'ZONE-CENTRAL',
    'Ernakulam Central (MG Road / Marine Drive / High Court / Panampilly / Kadavanthra)',
    ST_GeogFromText('SRID=4326;POLYGON((76.268 9.955, 76.308 9.955, 76.308 10.002, 76.268 10.002, 76.268 9.955))')
),
(
    'ZONE-ISLANDS',
    'Goshree & Vypin Islands (Vypin / Vallarpadam / Mulavukad)',
    ST_GeogFromText('SRID=4326;POLYGON((76.205 9.978, 76.272 9.978, 76.272 10.045, 76.205 10.045, 76.205 9.978))')
),
(
    'ZONE-EAST',
    'East Ernakulam (Vyttila / Palarivattom / Thrikkakara / Kakkanad)',
    ST_GeogFromText('SRID=4326;POLYGON((76.298 9.955, 76.375 9.955, 76.375 10.032, 76.298 10.032, 76.298 9.955))')
),
(
    'ZONE-NORTH',
    'North Kochi Corridor (Edappally / Kalamassery)',
    ST_GeogFromText('SRID=4326;POLYGON((76.285 10.015, 76.365 10.015, 76.365 10.085, 76.285 10.085, 76.285 10.015))')
)
ON CONFLICT (id) DO NOTHING;

INSERT INTO units (id, callsign, rank, station_id, zone_id, profile_type) VALUES
('unit-fk-01', 'KCH-FK-01', 'ASI',  'STN-FORT-KOCHI',    'ZONE-WEST',    'car'),
('unit-mt-02', 'KCH-MT-02', 'CPO',  'STN-MATTANCHERRY',  'ZONE-WEST',    'car'),
('unit-tp-03', 'KCH-TP-03', 'SCPO', 'STN-THOPPUMPADY',   'ZONE-WEST',    'car'),
('unit-hb-04', 'KCH-HB-04', 'CPO',  'STN-HARBOUR',       'ZONE-WEST',    'car'),
('unit-vy-05', 'KCH-VY-05', 'CPO',  'STN-VYPIN',         'ZONE-ISLANDS', 'car'),
('unit-ec-06', 'KCH-EC-06', 'SI',   'STN-EKM-CENTRAL',   'ZONE-CENTRAL', 'car'),
('unit-md-07', 'KCH-MD-07', 'CPO',  'STN-MARINE-DRIVE',  'ZONE-CENTRAL', 'foot'),
('unit-pn-08', 'KCH-PN-08', 'SCPO', 'STN-PANAMPILLY',    'ZONE-CENTRAL', 'car'),
('unit-vt-09', 'KCH-VT-09', 'CI',   'STN-VYTTILA',       'ZONE-EAST',    'car'),
('unit-pl-10', 'KCH-PL-10', 'ASI',  'STN-PALARIVATTOM',  'ZONE-EAST',    'car'),
('unit-kk-11', 'KCH-KK-11', 'CPO',  'STN-KAKKANAD',      'ZONE-EAST',    'car'),
('unit-ed-12', 'KCH-ED-12', 'ACP',  'STN-EDAPPALLY',     'ZONE-NORTH',   'car'),
('unit-kl-13', 'KCH-KL-13', 'SCPO', 'STN-KALAMASSERY',   'ZONE-NORTH',   'car'),
('unit-cmd-00','KCH-CMD-00','Admin','STN-COMMISSIONERATE','ZONE-CENTRAL','car')
ON CONFLICT (id) DO NOTHING;

-- Initial seed GPS positions along Kochi beats/stations (idempotent)
INSERT INTO positions (unit_id, ts, geom, speed_kmh, source)
SELECT v.unit_id, v.ts, v.geom, v.speed_kmh, v.source
FROM (VALUES
    ('unit-fk-01', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2421 9.9658)'), 0.0, 'SEED'),
    ('unit-mt-02', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2562 9.9585)'), 0.0, 'SEED'),
    ('unit-tp-03', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2597 9.9369)'), 0.0, 'SEED'),
    ('unit-hb-04', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2698 9.9502)'), 0.0, 'SEED'),
    ('unit-vy-05', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2335 9.9985)'), 0.0, 'SEED'),
    ('unit-ec-06', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2836 9.9765)'), 0.0, 'SEED'),
    ('unit-md-07', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2747 9.9822)'), 0.0, 'SEED'),
    ('unit-pn-08', NOW(), ST_GeogFromText('SRID=4326;POINT(76.2981 9.9655)'), 0.0, 'SEED'),
    ('unit-vt-09', NOW(), ST_GeogFromText('SRID=4326;POINT(76.3186 9.9672)'), 0.0, 'SEED'),
    ('unit-pl-10', NOW(), ST_GeogFromText('SRID=4326;POINT(76.3061 10.0014)'), 0.0, 'SEED'),
    ('unit-kk-11', NOW(), ST_GeogFromText('SRID=4326;POINT(76.3419 10.0159)'), 0.0, 'SEED'),
    ('unit-ed-12', NOW(), ST_GeogFromText('SRID=4326;POINT(76.3125 10.0261)'), 0.0, 'SEED'),
    ('unit-kl-13', NOW(), ST_GeogFromText('SRID=4326;POINT(76.3219 10.0553)'), 0.0, 'SEED'),
    ('unit-cmd-00',NOW(), ST_GeogFromText('SRID=4326;POINT(76.2764 9.9798)'), 0.0, 'SEED')
) AS v(unit_id, ts, geom, speed_kmh, source)
WHERE NOT EXISTS (SELECT 1 FROM positions LIMIT 1);
