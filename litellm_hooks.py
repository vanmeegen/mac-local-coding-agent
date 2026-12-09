"""litellm_hooks.py — loaded by LiteLLM via litellm.yaml (litellm_settings.callbacks).

LiteLLM forwards the claude.ai login (Authorization: Bearer sk-ant-oat…) that
Claude Code sends to every Anthropic-format upstream, including oMLX. Only the
claude-* routes need it, so drop it for everything else: the local models get
the request without your subscription token.
"""

from litellm.integrations.custom_logger import CustomLogger


class KeepClaudeLoginForClaudeOnly(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):  # noqa: ANN001, ANN201
        model = str(data.get("model") or "")
        if not model.startswith("claude-"):
            data.pop("provider_specific_header", None)
        return data


proxy_handler_instance = KeepClaudeLoginForClaudeOnly()
