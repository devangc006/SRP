from tests.conftest import sign_der_b64, sign_webcrypto_p1363_b64


def test_nonce_gated_arrival_geofence_and_p256_verification(client, p256_keypair):
    priv, pub_pem = p256_keypair
    unit_id = "unit-mt-02"

    # Register ECC P-256 public key for unit
    reg = client.post(f"/api/v1/units/{unit_id}/register-key", json={"public_key_pem": pub_pem})
    assert reg.status_code == 200

    # Create operation at Ernakulam Central (9.9742, 76.2815)
    op_resp = client.post(
        "/api/v1/operations",
        json={
            "title": "Arrival Verification Test",
            "dest_lat": 9.9742,
            "dest_lon": 76.2815,
            "deadline_minutes": 15,
            "unit_ids": [unit_id],
        },
    )
    assert op_resp.status_code == 200
    op_id = op_resp.json()["id"]

    # 1. Unit is currently at Mattancherry (~3km away) -> outside 50m geofence
    ch1 = client.post(f"/api/v1/operations/{op_id}/units/{unit_id}/arrival-challenge").json()
    assert ch1["within_geofence"] is False
    sig1 = sign_der_b64(priv, ch1["nonce"])
    fail_outside = client.post(
        f"/api/v1/operations/{op_id}/units/{unit_id}/arrive",
        json={"nonce": ch1["nonce"], "signature_b64": sig1},
    )
    assert fail_outside.status_code == 403
    assert "outside the 50m arrival geofence" in fail_outside.json()["detail"]

    # 2. Move unit inside 50m arrival geofence (~20m south of destination)
    client.post(
        "/api/v1/units/telemetry",
        json={"unit_id": unit_id, "lat": 9.97402, "lon": 76.2815, "speed_kmh": 15.0},
    )

    ch2 = client.post(f"/api/v1/operations/{op_id}/units/{unit_id}/arrival-challenge").json()
    assert ch2["within_geofence"] is True
    assert ch2["distance_to_dest_m"] <= 50.0

    # 3. Invalid signature inside geofence -> MUST fail 403
    bad_sig = sign_der_b64(priv, "wrong-nonce-payload")
    fail_sig = client.post(
        f"/api/v1/operations/{op_id}/units/{unit_id}/arrive",
        json={"nonce": ch2["nonce"], "signature_b64": bad_sig},
    )
    assert fail_sig.status_code == 403

    # 4. Valid WebCrypto raw IEEE P1363 signature inside geofence -> MUST succeed
    valid_p1363_sig = sign_webcrypto_p1363_b64(priv, ch2["nonce"])
    ok_resp = client.post(
        f"/api/v1/operations/{op_id}/units/{unit_id}/arrive",
        json={"nonce": ch2["nonce"], "signature_b64": valid_p1363_sig},
    )
    assert ok_resp.status_code == 200
    assert ok_resp.json()["state"] == "ARRIVED"

    # 5. Replaying the same single-use nonce -> MUST fail 403
    replay_resp = client.post(
        f"/api/v1/operations/{op_id}/units/{unit_id}/arrive",
        json={"nonce": ch2["nonce"], "signature_b64": valid_p1363_sig},
    )
    assert replay_resp.status_code == 403
    assert "already been consumed" in replay_resp.json()["detail"]
