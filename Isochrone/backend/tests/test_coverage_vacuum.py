import pytest


def test_coverage_vacuum_lifecycle(client):
    # Initially all 13 seeded Kochi beats are covered
    initial = client.get("/api/v1/coverage")
    assert initial.status_code == 200
    cov0 = initial.json()
    assert cov0["total_beats"] == 13
    assert cov0["uncovered_beats"] == 0
    assert cov0["coverage_pct"] == 100.0
    assert cov0["vacuum_geojson"] is None

    # Create an op pulling Mattancherry (1 unit) and Fort Kochi (1 of 2 units — reserve stays behind!)
    op_resp = client.post(
        "/api/v1/operations",
        json={
            "title": "VIP Cordon Mattancherry",
            "dest_lat": 9.965,
            "dest_lon": 76.255,
            "deadline_minutes": 15,
            "unit_ids": ["unit-mt-02", "unit-fk-01"],
            "routing_profile": "car",
        },
    )
    assert op_resp.status_code == 200
    op_id = op_resp.json()["id"]

    cov1 = client.get("/api/v1/coverage").json()
    beats_by_id = {b["id"]: b for b in cov1["beats"]}
    # Mattancherry lost its only unit -> uncovered
    assert beats_by_id["BEAT-MT-01"]["covered"] is False
    assert "KCH-MT-02" in beats_by_id["BEAT-MT-01"]["pulled_unit_callsigns"]
    assert cov1["uncovered_beats"] == 1
    assert cov1["vacuum_geojson"] is not None
    # Fort Kochi still has reserve unit-res-west -> stays covered
    assert beats_by_id["BEAT-FK-01"]["covered"] is True

    # Recommendations should prefer a unit that does not empty another beat
    recs = beats_by_id["BEAT-MT-01"]["recommendations"]
    assert len(recs) >= 1
    assert recs[0]["would_leave_beat_empty"] is False

    # Shift reserve unit-res-west to cover Mattancherry
    shift = client.post(
        "/api/v1/coverage/beats/BEAT-MT-01/assign-reserve",
        json={"unit_id": "unit-res-west", "operation_id": op_id},
    )
    assert shift.status_code == 200
    cov2 = shift.json()["coverage"]
    beats2 = {b["id"]: b for b in cov2["beats"]}
    assert beats2["BEAT-MT-01"]["covered"] is True
    assert beats2["BEAT-MT-01"]["covering_unit_id"] == "unit-res-west"
    assert cov2["uncovered_beats"] == 0

    # Release temporary cover -> hole reappears while op is active
    rel = client.post("/api/v1/coverage/beats/BEAT-MT-01/release-cover")
    assert rel.status_code == 200
    assert rel.json()["coverage"]["uncovered_beats"] == 1

    # Completing the operation releases units back to patrol and closes the vacuum
    done = client.patch(f"/api/v1/operations/{op_id}/status", json={"status": "COMPLETED"})
    assert done.status_code == 200
    assert done.json()["status"] == "COMPLETED"

    cov3 = client.get("/api/v1/coverage").json()
    assert cov3["uncovered_beats"] == 0
    assert cov3["coverage_pct"] == 100.0


def test_dashboard_overview_and_duty_status_guard(client):
    # Setting unit-kl-13 (only unit in BEAT-KL-01) to OFF_DUTY creates a vacuum
    r_off = client.patch("/api/v1/units/unit-kl-13/duty-status", json={"duty_status": "OFF_DUTY"})
    assert r_off.status_code == 200

    overview = client.get("/api/v1/dashboard/overview")
    assert overview.status_code == 200
    data = overview.json()
    assert data["coverage"]["uncovered_beats"] == 1
    assert any(t["type"] == "COVERAGE_VACUUM" and t["beat_id"] == "BEAT-KL-01" for t in data["tasks"])

    # Restore unit-kl-13 -> clear
    r_on = client.patch("/api/v1/units/unit-kl-13/duty-status", json={"duty_status": "PATROLLING"})
    assert r_on.status_code == 200
    cov = client.get("/api/v1/coverage").json()
    assert cov["uncovered_beats"] == 0
