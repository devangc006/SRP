import pytest


def test_fcm_token_registration_and_dispatch_hook(client, monkeypatch):
    # Register token for unit-fk-01
    reg = client.post(
        "/api/v1/units/unit-fk-01/fcm-token",
        json={"fcm_token": "fake-fcm-device-token-123456"},
    )
    assert reg.status_code == 200
    assert reg.json() == {"unit_id": "unit-fk-01", "fcm_registered": True}

    # Unknown unit -> 404
    bad = client.post(
        "/api/v1/units/no-such-unit/fcm-token",
        json={"fcm_token": "fake-fcm-device-token-123456"},
    )
    assert bad.status_code == 404

    # Verify create_operation triggers notifier when configured
    sent_calls = []

    runtime = client.app.state.runtime
    monkeypatch.setattr(runtime.fcm_notifier, "is_configured", lambda: True)

    async def fake_send(**kwargs):
        sent_calls.append(kwargs)
        return len(kwargs["tokens"])

    monkeypatch.setattr(runtime.fcm_notifier, "send_dispatch_alert", fake_send)

    op = client.post(
        "/api/v1/operations",
        json={
            "title": "FCM Dispatch Test",
            "dest_lat": 9.9742,
            "dest_lon": 76.2815,
            "deadline_minutes": 15,
            "unit_ids": ["unit-fk-01", "unit-ec-06"],
        },
    )
    assert op.status_code == 200
    assert len(sent_calls) == 1
    assert sent_calls[0]["tokens"] == ["fake-fcm-device-token-123456"]
    assert sent_calls[0]["event_type"] == "OPERATION_CREATED"
