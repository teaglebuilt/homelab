---
name: Feed Agent
description: Feed Agent for managing rss feeds
---

# Feed Agent

Invoke feed agent

```sh
curl -s -X POST localhost:8083/agents/kagent/feed-agent \
  -H 'Content-Type: application/json' \
  -H 'A2A-Version: 1.0' \
  -d '{
        "jsonrpc": "2.0",
        "id": "request-1",
        "method": "SendMessage",
        "params": {
          "message": {
            "messageId": "'$(uuidgen)'",
            "role": "ROLE_USER",
            "parts": [{"text": "What is 7 times 6? Answer with just the number."}]
          }
        }
      }'
```
