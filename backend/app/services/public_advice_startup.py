from collections.abc import AsyncIterator, Callable
from contextlib import asynccontextmanager, ExitStack
from hashlib import file_digest, sha256
import logging
import os
from pathlib import Path
import re

from fastapi import FastAPI

from app.services.gemini_public_advice import gemini_advice_runtime, gemini_text_generator
from app.services.postgres_public_advice import PostgresAdviceGenerationControl
from app.services.public_advice import PublicAdviceRuntime


_logger = logging.getLogger(__name__)
_TOKENIZER_HASH = "91d9cf86906f78e197021fda88214d448e5c120665d0243a8e776e046986c6bc"
_TEMPLATE_HASH = "0a2c8073c878ab1da004bee933a998606537bbb62016310352c7285c3f01c5b5"


def _verified_text(path: Path, expected_hash: str) -> str:
    data = path.read_bytes()
    if sha256(data).hexdigest() != expected_hash:
        raise ValueError("Unexpected local tokenizer artifact.")
    return data.decode("utf-8")


def load_gemini_input_counter(directory: Path) -> Callable[[str, str], int]:
    from jinja2.sandbox import SandboxedEnvironment
    from tokenizers import Tokenizer

    tokenizer_path = directory / "tokenizer.json"
    with tokenizer_path.open("rb") as artifact:
        if file_digest(artifact, "sha256").hexdigest() != _TOKENIZER_HASH:
            raise ValueError("Unexpected local tokenizer artifact.")
    tokenizer = Tokenizer.from_file(str(tokenizer_path))
    template = SandboxedEnvironment().from_string(
        _verified_text(directory / "chat_template.jinja", _TEMPLATE_HASH)
    )

    def count(system: str, prompt: str) -> int:
        formatted = template.render(
            messages=[
                {"role": "system", "content": system},
                {"role": "user", "content": prompt},
            ],
            add_generation_prompt=True,
            bos_token="<bos>",
        )
        return len(tokenizer.encode(formatted, add_special_tokens=False).ids)

    return count


def _configured_runtime(
    stack: ExitStack,
) -> tuple[PublicAdviceRuntime, Callable[[str, str], int]]:
    dsn = os.getenv("DRC_PUBLIC_ADVICE_GEMINI_POSTGRES_DSN", "").strip()
    api_key = os.getenv("DRC_PUBLIC_ADVICE_GEMINI_API_KEY", "").strip()
    tokenizer_dir = os.getenv("DRC_GEMINI_TOKENIZER_DIR", "").strip()
    per_user = int(os.getenv("DRC_PUBLIC_ADVICE_GEMINI_DAILY_PER_USER", ""))
    total = int(os.getenv("DRC_PUBLIC_ADVICE_GEMINI_DAILY_TOTAL", ""))
    if not (dsn and api_key and tokenizer_dir and per_user > 0 and total > 0):
        raise ValueError("Incomplete Gemini invite configuration.")
    if not PostgresAdviceGenerationControl(dsn).has_monthly_budget():
        raise ValueError("The invite ledger has no monthly budget.")

    count_input_tokens = load_gemini_input_counter(Path(tokenizer_dir))
    runtime = stack.enter_context(gemini_advice_runtime(
        dsn,
        per_user=per_user,
        total=total,
        api_key=api_key,
        count_input_tokens=count_input_tokens,
    ))
    return runtime, count_input_tokens


def _configured_chat_voice(stack: ExitStack, count_input_tokens: Callable[[str, str], int]):
    from elevenlabs.client import ElevenLabs  # Check availability before opening beta routes.

    from app.api.public_chat_voice import PublicChatVoiceRuntime
    from app.services.debug_advice_conversation import DebugAdviceConversationStore
    from app.services.mina_voice_output import synthesize_debug_mp3

    participant = os.getenv("DRC_PUBLIC_BETA_PARTICIPANT_ID", "").strip()
    voice_key = os.getenv("DRC_PUBLIC_BETA_ELEVENLABS_API_KEY", "").strip()
    voices = {
        character: os.getenv(f"DRC_PUBLIC_BETA_{name}_ELEVENLABS_VOICE_ID", "").strip()
        for character, name in (("gentle_mina", "MINA"), ("cheerful_sora", "SORA"), ("cool_rei", "REI"))
    }
    if (
        not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", participant)
        or not voice_key or not voices["gentle_mina"]
        or any(voice and not re.fullmatch(r"[A-Za-z0-9_-]{1,128}", voice) for voice in voices.values())
        or int(os.environ["DRC_PUBLIC_ADVICE_GEMINI_DAILY_PER_USER"]) != 1
    ):
        raise ValueError("Incomplete chat and voice beta configuration.")

    generate_reply = stack.enter_context(gemini_text_generator(
        api_key=os.environ["DRC_PUBLIC_ADVICE_GEMINI_API_KEY"],
        count_input_tokens=count_input_tokens,
        system="Reply in Japanese in one or two short sentences, at most 240 characters. Return only the reply.",
        max_input_tokens=4096,
    ))
    control = PostgresAdviceGenerationControl(os.environ["DRC_PUBLIC_ADVICE_GEMINI_POSTGRES_DSN"])
    return PublicChatVoiceRuntime(
        participants=frozenset({participant}),
        conversations=DebugAdviceConversationStore(ttl=1800, capacity=8, turn_limit=10),
        generate_reply=generate_reply,
        synthesize=lambda character, message: synthesize_debug_mp3(
            message=message, api_key=voice_key, voice_id=voices[character]
        ),
        has_voice=lambda character: bool(voices.get(character)),
        is_enabled=control.is_enabled,
    )


@asynccontextmanager
async def public_advice_lifespan(app: FastAPI) -> AsyncIterator[None]:
    with ExitStack() as stack:
        if os.getenv("DRC_PUBLIC_ADVICE_GEMINI_ENABLED") == "1":
            try:
                runtime, count_input_tokens = _configured_runtime(stack)
            except Exception:
                # SDK and database exceptions can contain secrets or configuration values.
                _logger.warning("Gemini invite advice could not be initialized.")
            else:
                app.state.public_advice_runtime = runtime
                stack.callback(delattr, app.state, "public_advice_runtime")
                if getattr(app.state, "public_chat_voice_enabled", False):
                    try:
                        beta = _configured_chat_voice(stack, count_input_tokens)
                    except Exception:
                        _logger.warning("Invite chat and voice could not be initialized.")
                    else:
                        app.state.public_chat_voice_runtime = beta
                        stack.callback(delattr, app.state, "public_chat_voice_runtime")
        yield
