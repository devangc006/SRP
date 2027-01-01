import asyncio
import os
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import get_settings
from .db import run_migrations
from .routers import auth, coverage, operations, simulator, traffic, units, ws
from .runtime import TacticalRuntime


async def _background_traffic_loop(runtime: TacticalRuntime, stop_event: asyncio.Event) -> None:
    settings = get_settings()
    while not stop_event.is_set():
        await runtime.traffic_poller.poll()
        try:
            await asyncio.wait_for(stop_event.wait(), timeout=settings.traffic_poll_interval_s)
        except asyncio.TimeoutError:
            continue


async def _background_convergence_loop(runtime: TacticalRuntime, stop_event: asyncio.Event) -> None:
    settings = get_settings()
    while not stop_event.is_set():
        try:
            for op in await runtime.repo.list_operations(active_only=True):
                await runtime.recompute_operation(op["id"])
                state = await runtime.build_operation_state(op["id"])
                if state:
                    await runtime.ws_manager.broadcast(
                        f"op:{op['id']}", "operation_updated", state.model_dump(mode="json")
                    )
        except Exception:
            pass
        try:
            await asyncio.wait_for(stop_event.wait(), timeout=settings.isochrone_recompute_interval_s)
        except asyncio.TimeoutError:
            continue


async def _background_simulator_loop(runtime: TacticalRuntime, stop_event: asyncio.Event) -> None:
    settings = get_settings()
    interval = max(2, settings.telemetry_interval_s)
    while not stop_event.is_set():
        try:
            await runtime.step_simulator_tick(dt_seconds=float(interval))
        except Exception:
            pass
        try:
            await asyncio.wait_for(stop_event.wait(), timeout=interval)
        except asyncio.TimeoutError:
            continue


def create_app(use_memory_repo: bool = False, enable_background_loops: bool = True) -> FastAPI:
    settings = get_settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        runtime = TacticalRuntime(use_memory_repo=use_memory_repo)
        app.state.runtime = runtime

        if not use_memory_repo:
            await run_migrations()
        await runtime.bootstrap_simulator_positions()

        stop_event = asyncio.Event()
        tasks: list[asyncio.Task] = []
        if enable_background_loops:
            tasks = [
                asyncio.create_task(_background_traffic_loop(runtime, stop_event)),
                asyncio.create_task(_background_convergence_loop(runtime, stop_event)),
                asyncio.create_task(_background_simulator_loop(runtime, stop_event)),
            ]
        try:
            yield
        finally:
            stop_event.set()
            for t in tasks:
                t.cancel()
            if tasks:
                await asyncio.gather(*tasks, return_exceptions=True)
            await runtime.valhalla.aclose()
            await runtime.osrm.aclose()

    app = FastAPI(
        title=settings.app_name,
        version="1.0.0",
        description=(
            "Pillar 2: Dynamic Tactical Isochrone and Convergence Engine for Kochi City Police Commissionerate. "
            "Exposes versioned REST (/api/v1) and WebSocket (/ws/v1) contracts for Flutter mobile clients and web UIs."
        ),
        lifespan=lifespan,
    )

    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    app.include_router(auth.router)
    app.include_router(coverage.router)
    app.include_router(operations.router)
    app.include_router(units.router)
    app.include_router(traffic.router)
    app.include_router(simulator.router)
    app.include_router(ws.router)

    @app.get("/health", tags=["Health"])
    async def health():
        rt: TacticalRuntime = app.state.runtime
        return {
            "status": "ok",
            "routing_engine": settings.routing_engine,
            "traffic_mode": rt.traffic_poller.mode,
            "connected_ws_units": rt.ws_manager.connected_unit_count(),
        }

    return app


_use_mem = os.getenv("USE_IN_MEMORY_STORE", "0") == "1"
app = create_app(use_memory_repo=_use_mem, enable_background_loops=True)
