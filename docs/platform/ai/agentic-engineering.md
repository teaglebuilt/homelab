# Agentic Engineering

## Agent Catalog

| Agent | Purpose |
| --- | --- |
| `solutions-architect` | design and architect engineering solutions |
| `workflow-builder` | design and build workflows on n8n |
| `sre-team` | system reliability and observability |

## Agent Evaluations

Agent definitions and the eval harness live in `teaglebuilt/platform-agents`
(`platform/ai/agents`). Run them from there:

```sh
task evals:run AGENT=solutions-architect CASE=qdrant-architecture
```

Each run writes `.eval-runs/<id>/` (response, trace, score) and records the result in the
`agent_learning` database through n8n workflow `agent-learning-capture`. Decision record:
`.ai/adr/0001-agent-evaluation-and-improvement-loop.md`.

## Agent Improvement
