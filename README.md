# Discourse personalized feed

This plugin provides a transparent personalized topic feed based on predefined interests and
recent Discourse activity. It is a working vertical slice intended for local evaluation before
production-scale ranking and operations work.

See [the architecture document](docs/architecture.md) for the data flow, ranking formula, privacy
boundary, operational limits, and acceptance criteria.

## Development

Install this repository at `plugins/discourse-personalized-feed`, migrate the development and test
databases, and enable `personalized_feed_enabled`. The plugin seeds three example interests:
`iPhone`, `Staff`, and `Star`. `Star` topics are created by members of a group with the name `star`.

Candidate refreshes and user-interest inference run as scheduled jobs. They can also be invoked
from the Rails console for a deterministic demo.
