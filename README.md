# Discourse personalized feed

This plugin provides a transparent personalized topic feed based on administrator-approved
interests and recent Discourse activity. It is a working vertical slice intended for local
evaluation before production-scale ranking and operations work.

See [the architecture document](docs/architecture.md) for the data flow, ranking formula, privacy
boundary, operational limits, and acceptance criteria.

## Development

Install this repository at `plugins/discourse-personalized-feed`, migrate the development and test
databases, and enable `personalized_feed_enabled`. The plugin deliberately seeds no interests or
editorial sources. Visit the Personalized feed page under the plugin's admin configuration to:

1. Analyze recent public activity into a bounded set of draft interests.
2. Preview representative topics and approve, merge, or reject each draft.
3. Create, rename, pause, resume, or delete semantic interests.
4. Add separate Staff or group editorial sources with an explicit weight.
5. Configure excluded categories and tags in site settings.

Candidate refreshes and user-interest inference run as scheduled jobs. They can also be invoked
from the Rails console for a deterministic demo.
