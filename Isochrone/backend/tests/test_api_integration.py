def test_end_to_end_convergence_lifecycle(client):
    # 1. Create operation with two Kochi units
    op_resp = client.post(
        "/api/v1/operations",
        json={
            "title": "Kochi Harbour Convergence",
            "dest_lat": 9.9742,
            "dest_lon": 76.2815,
            "deadline_minutes": 15,
            "unit_ids": ["unit-fk-01", "unit-ec-06"],
            "routing_profile": "car",
        },
    )
    assert op_resp.status_code == 200
    op_data = op_resp.json()
    op_id = op_data["id"]
    assert op_data["summary"]["total_assigned"] == 2
    assert op_data["isochrone_geojson"]["type"] == "Polygon"

    # 2. Officer acknowledges operation
    ack = client.post(f"/api/v1/operations/{op_id}/units/unit-ec-06/acknowledge")
    assert ack.status_code == 200
    assert ack.json()["state"] == "ACKNOWLEDGED"

    # 3. Officer sends telemetry inside isochrone & close to destination
    tel = client.post(
        "/api/v1/units/telemetry",
        json={"unit_id": "unit-ec-06", "lat": 9.9741, "lon": 76.2815, "speed_kmh": 28.0},
    )
    assert tel.status_code == 200
    assert tel.json()["inside_isochrone"] is True
    assert tel.json()["state"] == "INSIDE_ISOCHRONE"
    assert tel.json()["within_arrival_geofence"] is True

    # 4. Officer tactical view returns server-filtered peer
    tv = client.get("/api/v1/units/unit-ec-06/tactical-view").json()
    assert tv["active_operation"]["id"] == op_id
    assert len(tv["peers"]) == 1
    assert tv["peers"][0]["unit_id"] == "unit-fk-01"

    # 5. Mock TEE sign + arrive
    ch = client.post(f"/api/v1/operations/{op_id}/units/unit-ec-06/arrival-challenge").json()
    signed = client.post(
        f"/api/v1/operations/{op_id}/units/unit-ec-06/mock-tee-sign",
        json={"nonce": ch["nonce"]},
    ).json()
    arr = client.post(
        f"/api/v1/operations/{op_id}/units/unit-ec-06/arrive",
        json={"nonce": ch["nonce"], "signature_b64": signed["signature_b64"]},
    )
    assert arr.status_code == 200

    # 6. Admin summary reflects 1/2 Arrived
    final_op = client.get(f"/api/v1/operations/{op_id}").json()
    assert final_op["summary"]["arrived"] == 1
    assert "1/2 Arrived" in final_op["summary"]["summary_text"]
