from fastapi.testclient import TestClient
import pytest

from app.main import app as normal_app
from app.public_main import app, create_public_advice_app
from app.services.public_advice import InMemoryDailyAdviceQuota, PublicAdviceRuntime
from scripts.public_advice_invite import create_local_app


def registered_operations(routes):
    for route in routes:
        # Recent FastAPI versions keep included routers nested until dispatch.
        included_router = getattr(route, "original_router", None)
        if included_router is not None:
            yield from registered_operations(included_router.routes)
        else:
            yield (route.path, sorted(route.methods))


@pytest.mark.parametrize("fixed_response", [False, True])
def test_public_app_exposes_only_advice_and_health(monkeypatch, fixed_response):
    monkeypatch.delenv("DRC_PUBLIC_ADVICE_GEMINI_ENABLED", raising=False)
    monkeypatch.delenv("DRC_PUBLIC_ADVICE_POSTGRES_DSN", raising=False)
    candidate = create_local_app() if fixed_response else app
    with TestClient(candidate, follow_redirects=False) as client:
        assert sorted(registered_operations(candidate.routes)) == [
            ("/health", ["GET"]),
            ("/v1/advice", ["POST"]),
        ]

        response = client.get("/health")
        assert (response.status_code, response.json()) == (200, {"status": "ok"})
        response = client.post(
            "/v1/advice", json={"mood": "normal", "character_id": "gentle_mina"}
        )
        assert (response.status_code, response.json()) == (503, {"detail": "advice_unavailable"})

        methods = {"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "TRACE"}
        for path, allowed_method in (("/health", "GET"), ("/v1/advice", "POST")):
            for method in methods - {allowed_method}:
                response = client.request(method, path)
                assert response.status_code == 405, (method, path)
                assert response.headers["allow"] == allowed_method
            assert client.request(allowed_method, path + "/").status_code == 404

        # Every operation unique to the usual app must be absent, even if its handler is disabled there.
        for path, operations in normal_app.openapi()["paths"].items():
            if path not in {"/health", "/v1/advice"}:
                concrete_path = path.replace("{", "test-").replace("}", "")
                for method in operations:
                    assert client.request(method.upper(), concrete_path).status_code == 404, path

        for path in ("/docs", "/redoc", "/openapi.json", "/docs/oauth2-redirect"):
            assert client.get(path).status_code == 404
            assert client.head(path).status_code == 404


@pytest.mark.parametrize(("chat", "chat_ready", "combined", "advertised"), [
    (False, True, True, False),
    (True, False, True, False),
    (True, True, False, False),
    (True, True, True, True),
])
def test_health_only_advertises_available_conversation_sleep_advice(
    chat, chat_ready, combined, advertised
):
    candidate = create_public_advice_app(enable_chat_voice=chat)
    candidate.state.public_advice_runtime = PublicAdviceRuntime(
        authenticate=lambda _: None,
        quota=InMemoryDailyAdviceQuota(per_user=1, total=1),
        generate=lambda **_: "普通。",
        generate_with_sleep=lambda **_: "睡眠。",
        generate_with_sleep_and_expression=(lambda **_: ("助言。", "supportive"))
        if combined else None,
    )
    if chat_ready:
        candidate.state.public_chat_voice_runtime = object()
    with TestClient(candidate) as client:
        response = client.get("/health")
    assert (response.status_code, response.json()) == (200, {"status": "ok"})
    assert response.headers.get("X-DRC-Sleep-Advice") == ("1" if advertised else None)
