from dataclasses import dataclass
from secrets import token_urlsafe
from typing import Annotated, Callable

from fastapi import APIRouter, Depends, Header, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials
from pydantic import BaseModel, ConfigDict, Field, StringConstraints, field_validator

from app.api.public_advice import (
    PublicAdviceRoute,
    authenticate_advice_user,
    bearer,
    generate_advice_for_user,
    get_public_advice_runtime,
)
from app.models.advice import PublicAdviceRequest, PublicAdviceResponse, PublicAdviceWithExpression
from app.models.chat import ChatMessage
from app.services.debug_advice_conversation import (
    ConversationQuotaExceeded,
    ConversationReply,
    ConversationTurnConflict,
    ConversationUnavailable,
    DebugAdviceConversationStore,
    conversation_prompt,
)
from app.services.public_advice import PublicAdviceRuntime


router = APIRouter(prefix="/v1", route_class=PublicAdviceRoute)
_NO_STORE = {"Cache-Control": "no-store"}
Ref = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9_-]{32}$")]


class ConversationAdviceRequest(PublicAdviceRequest):
    total_sleep_minutes: Annotated[int, Field(ge=1, le=1440)] | None = None

    @field_validator("total_sleep_minutes")
    @classmethod
    def require_minutes_when_present(cls, value: int | None) -> int:
        if value is None:
            raise ValueError("Sleep minutes must be an integer.")
        return value


class AdviceRef(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    advice_ref: Ref


class SessionRef(BaseModel):
    model_config = ConfigDict(extra="forbid", strict=True)
    session_id: Ref


class TurnRequest(SessionRef):
    turn: int = Field(ge=1)
    message: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=400)]


class ReplyVoiceRequest(SessionRef):
    voice_ref: Ref


@dataclass(frozen=True)
class PublicChatVoiceRuntime:
    participants: frozenset[str]
    conversations: DebugAdviceConversationStore
    generate_reply: Callable[[str], str]
    synthesize: Callable[[str, str], bytes]
    has_voice: Callable[[str], bool]
    is_enabled: Callable[[], bool]


@dataclass(frozen=True)
class Access:
    user_id: str
    advice: PublicAdviceRuntime
    beta: PublicChatVoiceRuntime

    def require_enabled(self) -> None:
        try:
            enabled = self.beta.is_enabled()
        except Exception:
            enabled = False
        if not enabled:
            raise _error(503, "advice_unavailable")


def _error(status: int, detail: str) -> HTTPException:
    return HTTPException(status, detail, headers=_NO_STORE)


def _authenticate(
    request: Request,
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
) -> Access:
    advice = get_public_advice_runtime(request)
    user_id = authenticate_advice_user(credentials, advice)
    beta = getattr(request.app.state, "public_chat_voice_runtime", None)
    if beta is None:
        raise _error(503, "advice_unavailable")
    if user_id not in beta.participants:
        raise _error(403, "beta_access_denied")
    assert advice is not None
    return Access(user_id, advice, beta)


BetaAccess = Annotated[Access, Depends(_authenticate)]


@router.post("/conversation/advice")
def create_advice(
    body: ConversationAdviceRequest,
    response: Response,
    access: BetaAccess,
    expression: Annotated[str | None, Header(alias="X-DRC-Advice-Expression")] = None,
):
    advice = generate_advice_for_user(
        body, response, access.advice, access.user_id,
        total_sleep_minutes=body.total_sleep_minutes, include_expression=expression == "1",
    )
    has_voice = access.beta.has_voice(body.character_id)
    ref = access.beta.conversations.remember_advice(
        body.character_id, advice.message, owner=access.user_id, has_voice=has_voice
    )
    result = {"message": advice.message, "advice_ref": ref, "voice_available": has_voice}
    if isinstance(advice, PublicAdviceWithExpression) and advice.expression_tag is not None:
        result["expression_tag"] = advice.expression_tag
    return result


@router.post("/conversation/start")
def start(body: AdviceRef, response: Response, access: BetaAccess):
    store = access.beta.conversations
    try:
        session = store.start(body.advice_ref, owner=access.user_id)
    except ConversationUnavailable:
        raise _error(404, "conversation_unavailable") from None
    except ConversationQuotaExceeded:
        raise _error(429, "conversation_quota_exceeded") from None
    response.headers.update(_NO_STORE)
    return {"session_id": session, "turn_limit": store.turn_limit}


@router.post("/conversation/turn")
def turn(body: TurnRequest, response: Response, access: BetaAccess):
    access.require_enabled()

    def generate(character: str, advice: str, messages: list[ChatMessage]) -> ConversationReply:
        try:
            message = access.beta.generate_reply(conversation_prompt(character, advice, messages))
            validated = PublicAdviceResponse(message=message)
        except Exception:
            raise _error(502, "upstream_failure") from None
        voice_ref = token_urlsafe(24) if access.beta.has_voice(character) else None
        return ConversationReply(validated.message, "idle", voice_ref)

    try:
        reply = access.beta.conversations.reply(
            body.session_id, body.turn, body.message, generate, owner=access.user_id
        )
    except ConversationUnavailable:
        raise _error(404, "conversation_unavailable") from None
    except ConversationTurnConflict:
        raise _error(409, "conversation_turn_conflict") from None
    except ConversationQuotaExceeded:
        raise _error(429, "conversation_quota_exceeded") from None
    response.headers.update(_NO_STORE)
    return {"message": reply.message, "voice_ref": reply.voice_ref}


@router.post("/conversation/end")
def end(body: SessionRef, response: Response, access: BetaAccess):
    try:
        access.beta.conversations.end(body.session_id, owner=access.user_id)
    except ConversationUnavailable:
        raise _error(404, "conversation_unavailable") from None
    response.headers.update(_NO_STORE)
    return {"closed": True}


def _synthesize(access: Access, character: str, message: str) -> bytes:
    try:
        audio = access.beta.synthesize(character, message)
    except Exception:
        raise _error(502, "upstream_failure") from None
    if not audio or len(audio) > 2 * 1024 * 1024:
        raise _error(502, "upstream_failure")
    return audio


@router.post("/advice/voice")
def advice_voice(body: AdviceRef, access: BetaAccess) -> Response:
    access.require_enabled()
    try:
        source = access.beta.conversations.reserve_advice_voice(body.advice_ref, owner=access.user_id)
    except ConversationUnavailable:
        raise _error(404, "voice_unavailable") from None
    except ConversationQuotaExceeded:
        raise _error(429, "voice_quota_exceeded") from None
    return Response(_synthesize(access, *source), media_type="audio/mpeg", headers=_NO_STORE)


@router.post("/conversation/voice")
def reply_voice(body: ReplyVoiceRequest, access: BetaAccess) -> Response:
    access.require_enabled()
    store = access.beta.conversations
    try:
        source = store.resolve_voice(
            body.session_id, body.voice_ref, owner=access.user_id, reserve=True
        )
    except ConversationQuotaExceeded:
        raise _error(429, "voice_quota_exceeded") from None
    if source is None:
        raise _error(404, "voice_unavailable")
    audio = _synthesize(access, *source)
    if store.resolve_voice(body.session_id, body.voice_ref, owner=access.user_id) is None:
        raise _error(404, "voice_unavailable")
    return Response(audio, media_type="audio/mpeg", headers=_NO_STORE)
