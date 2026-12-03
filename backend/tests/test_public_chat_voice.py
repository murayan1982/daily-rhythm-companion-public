from dataclasses import replace
from datetime import UTC, datetime, timedelta
import json
from unittest.mock import Mock

import httpx

from fastapi.testclient import TestClient
import pytest

from app.api.public_chat_voice import PublicChatVoiceRuntime
from app.public_main import create_public_advice_app
from app.services.debug_advice_conversation import DebugAdviceConversationStore
from app.services.gemini_public_advice import GEMINI_SDK_VERSION, gemini_advice_runtime
from app.services.public_advice import InMemoryDailyAdviceQuota, PublicAdviceRuntime


_ADVICE = "/v1/conversation/advice"
_START = "/v1/conversation/start"
_TURN = "/v1/conversation/turn"
_END = "/v1/conversation/end"
_VOICE = "/v1/advice/voice"
_REPLY_VOICE = "/v1/conversation/voice"
_INPUT = {"mood": "normal", "character_id": "gentle_mina"}


@pytest.fixture
def beta():
    app = create_public_advice_app(enable_chat_voice=True)
    now = datetime.now(UTC)
    active = now + timedelta(hours=1)
    tokens = {
        "owner-token": ("owner", active, False),
        "other-token": ("other", active, False),
        "expired-token": ("owner", now - timedelta(seconds=1), False),
        "revoked-token": ("owner", active, True),
        "outside-token": ("outside", active, False),
    }
    advice_calls, reply_calls, audio_calls = [], [], []
    enabled = [True]
    failed = set()

    def authenticate(token):
        record = tokens.get(token)
        if record and not record[2] and record[1] > now:
            return record[0]
        return None

    def advice(**kwargs):
        advice_calls.append(kwargs)
        return "今日のアドバイス。"

    def reply(prompt):
        reply_calls.append(prompt)
        if "reply" in failed:
            raise RuntimeError("Synthetic failure")
        return f"返信{len(reply_calls)}。"

    def synthesize(character, message):
        audio_calls.append((character, message))
        if "audio" in failed:
            raise RuntimeError("Synthetic failure")
        return b"ID3-test"

    app.state.public_advice_runtime = PublicAdviceRuntime(
        authenticate, InMemoryDailyAdviceQuota(per_user=1, total=2), advice
    )
    app.state.public_chat_voice_runtime = PublicChatVoiceRuntime(
        frozenset({"owner", "other"}),
        DebugAdviceConversationStore(ttl=1800, capacity=8, turn_limit=10),
        reply, synthesize, lambda character: character == "gentle_mina", lambda: enabled[0],
    )
    client = TestClient(app)

    def post(path, payload, token="owner-token"):
        return client.post(path, json=payload, headers={"Authorization": "Bearer " + token})

    return post, advice_calls, reply_calls, audio_calls, tokens, enabled, failed


def test_advice_chat_and_both_audio_quotas(beta):
    post, advice_calls, replies, audio, *_ = beta
    assert post(_ADVICE, {**_INPUT, "total_sleep_minutes": 0}).status_code == 422
    advice = post(_ADVICE, _INPUT).json()
    anchor = {"advice_ref": advice["advice_ref"]}
    assert advice["voice_available"]
    assert post(_ADVICE, _INPUT).json() == {"detail": "user_quota_exceeded"}
    assert post(_VOICE, {**anchor, "message": "任意の本文"}).status_code == 422
    assert not replies and not audio
    original = post(_VOICE, anchor)
    assert original.content == b"ID3-test" and original.headers["content-type"] == "audio/mpeg"
    assert original.headers["cache-control"] == "no-store"
    assert post(_VOICE, anchor).json() == {"detail": "voice_quota_exceeded"}
    started = post(_START, anchor).json()
    assert started["turn_limit"] == 10
    assert post(_START, anchor).json() == started
    session = {"session_id": started["session_id"]}
    assert not replies

    latest = None
    for n in range(1, 11):
        request = {**session, "turn": n, "message": f"会話の入力{n}"}
        result = post(_TURN, request)
        assert result.status_code == 200
        latest = result.json()
        if n == 2:
            assert post(_TURN, request).json() == latest
        if n in (2, 5, 10):
            voice = post(_REPLY_VOICE, {**session, "voice_ref": latest["voice_ref"]})
            assert voice.status_code == 200 and voice.content == b"ID3-test"

    assert "会話の入力1" in replies[-1] and "返信1。" in replies[-1]
    assert len(advice_calls) == 1 and len(replies) == 10
    assert audio == [("gentle_mina", text) for text in ("今日のアドバイス。", "返信2。", "返信5。", "返信10。")]
    assert post(_TURN, {**session, "turn": 11, "message": "追加"}).json() == {
        "detail": "conversation_quota_exceeded"
    }
    assert post(_REPLY_VOICE, {**session, "voice_ref": latest["voice_ref"]}).json() == {
        "detail": "voice_quota_exceeded"
    }
    assert post(_END, session).json() == {"closed": True}
    assert post(_REPLY_VOICE, {**session, "voice_ref": latest["voice_ref"]}).status_code == 404
    assert post(_START, anchor).status_code == 429
    assert len(replies) == 10 and len(audio) == 4


@pytest.mark.parametrize(("header", "character", "metadata", "expected"), [
    (None, "gentle_mina", "", None),
    ("0", "gentle_mina", "", None),
    ("1", "gentle_mina", "\nExpression: supportive", "supportive"),
    ("1", "cheerful_sora", "\nExpression: happy", "happy"),
    ("1", "cool_rei", "\nExpression: thinking", "thinking"),
    ("1", "gentle_mina", "\n**Expression:** supportive", "supportive"),
    ("1", "cool_rei", "\n`expression_tag：thinking`", "thinking"),
    ("1", "gentle_mina", "\nExpression: supportive\nExpression: idle", None),
    ("1", "gentle_mina", "\nExpression: idle", None),
    ("1", "gentle_mina", "\nExpression: happy", None),
    ("1", "gentle_mina", "\nExpression: something-new", None),
    ("1", "gentle_mina", "", None),
])
@pytest.mark.parametrize("minutes", [None, 1, 1440])
def test_initial_advice_expression_is_opt_in_and_uses_one_reserved_call(
    header, character, metadata, expected, minutes
):
    sdk = pytest.importorskip("google.genai")
    if sdk.__version__ != GEMINI_SDK_VERSION:
        pytest.skip(f"This transport test requires google-genai {GEMINI_SDK_VERSION}.")
    requests, replies, audio = [], [], []
    body = "今日のアドバイス。"
    quota = Mock(wraps=InMemoryDailyAdviceQuota(per_user=1, total=1))

    def upstream(request):
        quota.reserve.assert_called_once_with("owner")
        requests.append(json.loads(request.content))
        return httpx.Response(200, json={
            "candidates": [{
                "content": {"role": "model", "parts": [{"text": body + metadata}]},
                "finishReason": "STOP",
            }],
            "usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 15},
        })

    def reply(prompt):
        replies.append(prompt)
        return "返信。"

    def synthesize(character_id, message):
        audio.append((character_id, message))
        return b"ID3-test"

    app = create_public_advice_app(enable_chat_voice=True)
    app.state.public_chat_voice_runtime = PublicChatVoiceRuntime(
        frozenset({"owner"}),
        DebugAdviceConversationStore(ttl=1800, capacity=8, turn_limit=10),
        reply, synthesize, lambda _: True, lambda: True,
    )
    with gemini_advice_runtime(
        "unused", per_user=1, total=1, api_key="mock-only",
        count_input_tokens=lambda *_: 100, transport=httpx.MockTransport(upstream),
    ) as runtime, TestClient(app) as client:
        app.state.public_advice_runtime = replace(
            runtime, authenticate=lambda token: "owner" if token == "admitted" else None,
            quota=quota,
        )
        payload = {**_INPUT, "character_id": character}
        if minutes is not None:
            payload["total_sleep_minutes"] = minutes
        headers = {"X-DRC-Advice-Expression": header} if header is not None else {}
        assert client.post(_ADVICE, json=payload, headers=headers).status_code == 401
        quota.reserve.assert_not_called()
        assert not requests

        client.headers["Authorization"] = "Bearer admitted"
        result = client.post(_ADVICE, json=payload, headers=headers)
        assert result.status_code == 200
        assert result.headers["cache-control"] == "no-store"
        advice = result.json()
        anchor = {"advice_ref": advice["advice_ref"]}
        expected_response = {"message": body, **anchor, "voice_available": True}
        if expected:
            expected_response["expression_tag"] = expected
        assert advice == expected_response
        assert len(requests) == 1
        request = requests[0]
        prompt = request["contents"][0]["parts"][0]["text"]
        if minutes is None:
            assert "Actual sleep last night:" not in prompt
        else:
            assert f"Actual sleep last night: {minutes} minutes." in prompt
        assert ("Expression:" in prompt) == (header == "1")
        if expected:
            assert f"Expression: {expected}" in prompt
        assert request["generationConfig"]["maxOutputTokens"] == 256

        reached_limit = client.post(_ADVICE, json=payload, headers=headers)
        assert reached_limit.status_code == 429
        assert len(requests) == 1
        assert client.post(_VOICE, json=anchor).status_code == 200
        assert audio == [(character, body)]
        session = client.post(_START, json=anchor).json()["session_id"]
        assert client.post(_TURN, json={
            "session_id": session, "turn": 1, "message": "こんにちは"
        }).status_code == 200
        assert body in replies[0]
        assert all(line not in replies[0] for line in metadata.strip().splitlines())


@pytest.mark.parametrize("minutes", [0, -1, 1441, True, "367", 367.0, None])
def test_public_conversation_rejects_invalid_sleep_before_generating(beta, minutes):
    post, advice_calls, *_ = beta
    response = post(_ADVICE, {**_INPUT, "total_sleep_minutes": minutes})
    assert response.status_code == 422
    assert response.json() == {"detail": "invalid_request"}
    assert advice_calls == []
    assert post("/v1/advice", {**_INPUT, "total_sleep_minutes": 367}).status_code == 422
    assert advice_calls == []
    # An invalid request leaves the participant's one daily slot available.
    assert post(_ADVICE, _INPUT).status_code == 200
    assert len(advice_calls) == 1


def test_all_references_require_a_current_invite_with_matching_owner(beta):
    post, advice_calls, replies, audio, tokens, enabled, _ = beta
    anchor = {"advice_ref": post(_ADVICE, _INPUT).json()["advice_ref"]}
    assert post(_START, anchor, "other-token").status_code == 404
    assert post(_VOICE, anchor, "other-token").status_code == 404
    assert post(_START, anchor, "outside-token").status_code == 403
    session = {"session_id": post(_START, anchor).json()["session_id"]}
    request = {**session, "turn": 1, "message": "こんにちは"}
    assert post(_TURN, request, "other-token").status_code == 404
    reply = post(_TURN, request).json()
    voice = {**session, "voice_ref": reply["voice_ref"]}
    assert post(_REPLY_VOICE, voice, "other-token").status_code == 404
    assert post(_END, session, "other-token").status_code == 404
    for token in ("invalid", "expired-token", "revoked-token"):
        for path, body in ((_ADVICE, _INPUT), (_START, anchor), (_TURN, request),
                           (_END, session), (_VOICE, anchor), (_REPLY_VOICE, voice)):
            assert post(path, body, token).json() == {"detail": "authentication_required"}
    tokens["owner-token"] = tokens["revoked-token"]
    assert post(_REPLY_VOICE, voice).status_code == 401
    tokens["owner-token"] = ("owner", datetime.now(UTC) + timedelta(hours=1), False)
    enabled[0] = False
    assert post(_TURN, {**request, "turn": 2}).status_code == 503
    assert post(_VOICE, anchor).status_code == 503
    assert post(_REPLY_VOICE, voice).status_code == 503
    assert post(_END, session).status_code == 200
    assert len(advice_calls) == len(replies) == 1 and audio == []


def test_failed_provider_attempts_keep_their_own_limits(beta):
    post, _, replies, audio, _, _, failed = beta
    anchor = {"advice_ref": post(_ADVICE, _INPUT).json()["advice_ref"]}
    failed.update({"audio", "reply"})
    assert post(_VOICE, anchor).status_code == 502
    assert post(_VOICE, anchor).status_code == 429
    session = {"session_id": post(_START, anchor).json()["session_id"]}
    request = {**session, "turn": 1, "message": "こんにちは"}
    for _ in range(10):
        assert post(_TURN, request).status_code == 502
    assert post(_TURN, request).status_code == 429
    assert len(replies) == 10 and len(audio) == 1


def test_chat_routes_are_opt_in_and_unconfigured_routes_fail_closed():
    assert TestClient(create_public_advice_app()).post(_ADVICE, json=_INPUT).status_code == 404
    app = create_public_advice_app(enable_chat_voice=True)
    app.state.public_advice_runtime = PublicAdviceRuntime(
        lambda _: "owner",
        InMemoryDailyAdviceQuota(per_user=1, total=1),
        lambda **_: pytest.fail("Unexpected upstream call"),
    )
    result = TestClient(app).post(
        _ADVICE, json=_INPUT, headers={"Authorization": "Bearer valid-test-token"}
    )
    assert result.status_code == 503
    assert result.json() == {"detail": "advice_unavailable"}


def test_fixed_response_factory_wires_advice_chat_and_audio(monkeypatch, tmp_path):
    from scripts import public_advice_invite

    fixture = tmp_path / "test.mp3"
    fixture.write_bytes(b"ID3-test")
    monkeypatch.setenv("DRC_PUBLIC_ADVICE_POSTGRES_DSN", "unused")
    monkeypatch.setenv("DRC_PUBLIC_ADVICE_TEST_MODEL", "local-synthetic-v1")
    monkeypatch.setenv("DRC_PUBLIC_ADVICE_TEST_PER_USER", "1")
    monkeypatch.setenv("DRC_PUBLIC_ADVICE_TEST_TOTAL", "1")
    monkeypatch.setenv("DRC_PUBLIC_BETA_PARTICIPANT_ID", "owner")
    monkeypatch.setenv("DRC_PUBLIC_BETA_TEST_MP3", str(fixture))
    monkeypatch.setattr(
        public_advice_invite, "postgres_advice_runtime",
        lambda *args, **kwargs: PublicAdviceRuntime(
            lambda token: "owner" if token == "owner-token" else None,
            InMemoryDailyAdviceQuota(per_user=1, total=1),
            lambda **kwargs: "固定アドバイス。",
        ),
    )
    monkeypatch.setattr(
        public_advice_invite.PostgresAdviceGenerationControl, "is_enabled", lambda self: True
    )
    with TestClient(public_advice_invite.create_chat_voice_test_app()) as client:
        client.headers["Authorization"] = "Bearer owner-token"
        advice = client.post(_ADVICE, json=_INPUT)
        assert advice.status_code == 200
        anchor = {"advice_ref": advice.json()["advice_ref"]}
        assert client.post(_VOICE, json=anchor).content == b"ID3-test"
        session = client.post(_START, json=anchor).json()["session_id"]
        reply = client.post(_TURN, json={"session_id": session, "turn": 1, "message": "こんにちは"})
        assert reply.status_code == 200
        assert client.post(_REPLY_VOICE, json={
            "session_id": session, "voice_ref": reply.json()["voice_ref"],
        }).content == b"ID3-test"
