from fastapi import Request

from .runtime import TacticalRuntime


def get_runtime(request: Request) -> TacticalRuntime:
    """FastAPI dependency returning the initialized TacticalRuntime singleton."""
    return request.app.state.runtime
