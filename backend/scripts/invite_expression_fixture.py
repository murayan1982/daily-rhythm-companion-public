"""Fixed-response API for checking the invite advice expression on a device."""

from hmac import compare_digest
import os
from typing import Annotated

from fastapi import Depends, FastAPI, Header, HTTPException, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from app.models.advice import PublicAdviceRequest


app = FastAPI(openapi_url=None, docs_url=None, redoc_url=None, redirect_slashes=False)
bearer = HTTPBearer(auto_error=False)


def require_fixture_token(
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
) -> None:
    expected = os.getenv("DRC_EXPRESSION_TEST_TOKEN", "")
    if not expected or credentials is None or not compare_digest(
        credentials.credentials.encode(), expected.encode()
    ):
        raise HTTPException(
            status_code=401,
            detail="authentication_required",
            headers={"WWW-Authenticate": "Bearer", "Cache-Control": "no-store"},
        )


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/v1/conversation/advice", dependencies=[Depends(require_fixture_token)])
def advice(
    body: PublicAdviceRequest,
    response: Response,
    expression: Annotated[str | None, Header(alias="X-DRC-Advice-Expression")] = None,
):
    if body.character_id != "gentle_mina":
        raise HTTPException(422, "invalid_request")
    response.headers["Cache-Control"] = "no-store"
    result = {
        "message": "表情確認用の固定アドバイスです。ひと息ついて、できることから始めましょう。",
        "advice_ref": "MinaExpressionFixtureAdvice00001",
        "voice_available": False,
    }
    if body.mood == "normal" and expression == "1":
        result["expression_tag"] = "supportive"
    return result
