import pytest
from shapely.geometry import shape

from app.isochrone_builder import IsochroneBuilder, point_in_geojson_polygon
from app.traffic_poller import TrafficPoller


@pytest.mark.asyncio
async def test_isochrone_st_within_boundary_detection():
    poller = TrafficPoller()
    poller.set_mode("SIMULATED", "KOCHI_OFF_PEAK")
    builder = IsochroneBuilder(poller)

    # Destination: Ernakulam Central / MG Road (9.9742, 76.2815), tight 4-min window
    poly = await builder.build_isochrone(9.9742, 76.2815, remaining_s=240.0, profile="car", siren_active=True)
    assert poly["type"] == "Polygon"
    geom = shape(poly)
    assert geom.is_valid and geom.area > 0

    # Destination itself and immediate MG Road point must be INSIDE isochrone (ST_Within)
    assert point_in_geojson_polygon(9.9742, 76.2815, poly) is True
    assert point_in_geojson_polygon(9.9765, 76.2836, poly) is True

    # Distant Kalamassery (~9 km away) must be OUTSIDE a 4-min isochrone
    assert point_in_geojson_polygon(10.0553, 76.3219, poly) is False


@pytest.mark.asyncio
async def test_corridor_congestion_contracts_isochrone():
    poller = TrafficPoller()
    builder = IsochroneBuilder(poller)

    poller.set_mode("SIMULATED", "KOCHI_OFF_PEAK")
    off_peak = await builder.build_isochrone(9.9742, 76.2815, remaining_s=600.0, profile="car", siren_active=False)

    poller.set_mode("SIMULATED", "BRIDGE_LOCKDOWN")
    poller.set_corridor_override("mg_road", 4.5)
    congested = await builder.build_isochrone(9.9742, 76.2815, remaining_s=600.0, profile="car", siren_active=False)

    assert shape(congested).area < shape(off_peak).area
