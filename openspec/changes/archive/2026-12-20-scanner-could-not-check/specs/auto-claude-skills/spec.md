## ADDED Requirements

### Requirement: User-action commands are not model-invocable
The commands `/setup`, `/investigate` and `/skill-explain` MUST carry `disable-model-invocation: true` in their frontmatter, and any push-gate remedy that names `/setup` MUST tell the agent to ask the user to run it.

#### Scenario: backbone missing at push
- **WHEN** the push gate denies because the superpowers backbone is not installed
- **THEN** the deny text SHALL say to ask the user to run `/setup` (`/auto-claude-skills:setup`)
