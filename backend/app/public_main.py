import os

from fastapi import FastAPI, Request, Response

from app.api.public_advice import get_public_advice_runtime
from app.api.public_advice import router as advice_router
from app.services.public_advice_startup import public_advice_lifespan


def health(request: Request, response: Response):
    advice = get_public_advice_runtime(request)
    response.headers["Cache-Control"] = "no-store"
    if (
        getattr(request.app.state, "public_chat_voice_enabled", False)
        and getattr(request.app.state, "public_chat_voice_runtime", None) is not None
        and advice is not None
        and advice.generate_with_sleep_and_expression is not None
    ):
        response.headers["X-DRC-Sleep-Advice"] = "1"
    return {"status": "ok"}


def create_public_advice_app(*, lifespan=None, enable_chat_voice: bool = False) -> FastAPI:
    app = FastAPI(
        title="Daily Rhythm Companion Public Advice API",
        lifespan=lifespan,
        openapi_url=None,
        docs_url=None,
        redoc_url=None,
        swagger_ui_oauth2_redirect_url=None,
        redirect_slashes=False,
    )
    app.include_router(advice_router)
    if enable_chat_voice:
        from app.api.public_chat_voice import router as chat_voice_router

        app.include_router(chat_voice_router)
        app.state.public_chat_voice_enabled = True
    app.add_api_route("/health", health, methods=["GET"])
    return app


app = create_public_advice_app(
    lifespan=public_advice_lifespan,
    enable_chat_voice=os.getenv("DRC_PUBLIC_BETA_CHAT_VOICE_ENABLED") == "1",
)
