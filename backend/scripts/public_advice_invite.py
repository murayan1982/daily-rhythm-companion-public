"""Local operator commands and a provider-free ASGI entry point for invite testing."""

import argparse
from datetime import UTC, timedelta
import os
from pathlib import Path
from uuid import UUID

from fastapi import FastAPI

from app.public_main import create_public_advice_app
from app.services.advice_cost import LOCAL_TEST_MODEL
from app.services.postgres_public_advice import (
    PostgresAdviceGenerationControl,
    PostgresAdviceInvites,
    postgres_advice_runtime,
)


_DSN_ENV = "DRC_PUBLIC_ADVICE_POSTGRES_DSN"


def _test_advice(*, model: str, prompt: str, max_input_tokens: int, max_output_tokens: int) -> str:
    return "今日は自分のペースでいこう。"


def create_local_app() -> FastAPI:
    return _create_test_app(enable_chat_voice=False)


def create_chat_voice_test_app() -> FastAPI:
    return _create_test_app(enable_chat_voice=True)


def _create_test_app(*, enable_chat_voice: bool) -> FastAPI:
    app = create_public_advice_app(enable_chat_voice=enable_chat_voice)
    dsn = os.getenv(_DSN_ENV)
    try:
        per_user = int(os.getenv("DRC_PUBLIC_ADVICE_TEST_PER_USER", ""))
        total = int(os.getenv("DRC_PUBLIC_ADVICE_TEST_TOTAL", ""))
    except ValueError:
        return app
    if (
        dsn and per_user > 0 and total > 0
        and os.getenv("DRC_PUBLIC_ADVICE_TEST_MODEL") == LOCAL_TEST_MODEL.name
    ):
        app.state.public_advice_runtime = postgres_advice_runtime(
            dsn, per_user=per_user, total=total, model=LOCAL_TEST_MODEL, provider=_test_advice
        )
        if enable_chat_voice:
            from app.api.public_chat_voice import PublicChatVoiceRuntime
            from app.services.debug_advice_conversation import DebugAdviceConversationStore

            participant = os.getenv("DRC_PUBLIC_BETA_PARTICIPANT_ID", "").strip()
            audio_path = os.getenv("DRC_PUBLIC_BETA_TEST_MP3", "").strip()
            if participant and audio_path:
                with Path(audio_path).open("rb") as fixture:
                    audio = fixture.read(2 * 1024 * 1024 + 1)
                if not 0 < len(audio) <= 2 * 1024 * 1024:
                    raise ValueError("The test MP3 must be nonempty and at most 2 MiB.")
                app.state.public_chat_voice_runtime = PublicChatVoiceRuntime(
                    participants=frozenset({participant}),
                    conversations=DebugAdviceConversationStore(ttl=1800, capacity=8, turn_limit=10),
                    generate_reply=lambda prompt: "会話の練習を続けましょう。",
                    synthesize=lambda character, message: audio,
                    has_voice=lambda character: True,
                    is_enabled=PostgresAdviceGenerationControl(dsn).is_enabled,
                )
    return app


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("init-db")
    issue = commands.add_parser("issue")
    issue.add_argument("user_id")
    issue.add_argument("--ttl-hours", type=int, required=True)
    revoke = commands.add_parser("revoke")
    revoke.add_argument("token_id", type=UUID)
    budget = commands.add_parser("set-monthly-budget")
    budget.add_argument("units", type=int)
    commands.add_parser("pause")
    commands.add_parser("resume")
    args = parser.parse_args()
    dsn = os.getenv(_DSN_ENV)
    if not dsn:
        parser.error(f"{_DSN_ENV} is required.")

    invites = PostgresAdviceInvites(dsn)
    try:
        if args.command == "init-db":
            invites.initialize_schema()
            print("Invite schema ready.")
        elif args.command == "revoke":
            if not invites.revoke(args.token_id):
                parser.exit(1, "Token not found or already revoked.\n")
            print("Token revoked.")
        elif args.command == "set-monthly-budget":
            PostgresAdviceGenerationControl(dsn).set_monthly_budget(args.units)
            print("Monthly budget updated.")
        elif args.command in ("pause", "resume"):
            PostgresAdviceGenerationControl(dsn).set_enabled(args.command == "resume")
            print("Generation enabled." if args.command == "resume" else "Generation paused.")
        else:
            issued = invites.issue(args.user_id, timedelta(hours=args.ttl_hours))
            print(f"Token ID: {issued.token_id}")
            print(f"Expires (UTC): {issued.expires_at.astimezone(UTC).isoformat()}")
            print(f"Bearer token (displayed once): {issued.bearer_token}")
    except Exception:
        # Connection and SQL errors can include connection parameters.
        parser.exit(1, "Invite operation failed. Check settings and database availability.\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
