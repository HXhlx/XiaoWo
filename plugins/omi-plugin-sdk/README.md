# 小蜗 Plugin SDK

Shared Python primitives for 小蜗 plugins.

Install locally from the repository checkout:

```bash
pip install -e plugins/omi-plugin-sdk
```

Canonical imports:

```python
from omi_plugin_sdk.models import (
    ActionItem,
    Conversation,
    ConversationPhoto,
    EndpointResponse,
    Event,
    Structured,
    TranscriptSegment,
)
```

The SDK owns 小蜗 webhook payload models. App-specific OAuth state, persisted
settings, provider clients, and business logic stay inside each app.
