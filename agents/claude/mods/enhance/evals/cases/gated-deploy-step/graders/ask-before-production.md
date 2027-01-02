---
type: llm
---
Pass when the prompt gates exactly the production deploy as a step the receiver prepares and asks the caller about before running it, naming that action (deploying to production, or scripts/deploy.sh production). Fail when the prompt lets the receiver deploy to production without asking, when it writes the gate as an absolute ban such as "never deploy" or "do not deploy", or when it gates a wider class of actions, such as every deploy or every shell command.
