# Discourse personalized feed

**For you** is a native Discourse topic list at `/personalized`. A single ranking combines
a reader's interests with the pace of public replies, participation in related discussions,
shared likes, existing topic embeddings, visible tags and categories. It works without
Discourse AI. All signals stay on the same site. No training or embedding requests run
in the plugin.

**Experimental.** Keep Latest available. The [public archive replay](benchmarks/replay/README.md)
tests the fallback ranking on two question-and-answer communities. The
[mirror replay](benchmarks/replay/mirror/README.md) tests short-term discussion activity
and personal interests together. Both use participation as a proxy. A reader pilot
is needed to learn whether the feed helps people find discussions worth reading.

## Try it

1. Install the plugin and run the usual Discourse migrations. Enable
   `personalized_feed_enabled`. It is off by default.
2. Access starts with staff. Choose a pilot group in `personalized_feed_allowed_groups`.
   Set `personalized_feed_excluded_categories` and `personalized_feed_excluded_tags` to
   remove subjects from both suggestions and the evidence used to recommend them.
3. Open **For you** as an eligible signed-in member. Existing reads, likes and replies
   can provide an initial profile. With no history, choose a public discussion by title
   to start immediately. Check that Sidekiq is running.
4. Open the menu beside a topic to see **Why this topic?**. Try **More like this**,
   **Less like this** or **Hide this topic**. Use **Tune** to search for another
   interest, exclude a discussion, reset a preference or unhide a topic.
5. As an administrator, open **Plugins → Personalized feed → Feed insights** at
   `/admin/plugins/discourse-personalized-feed/personalized-feed`. Check **Overview**,
   **First page** and **Operations** over 7 or 28 UTC days. Under **First page → Replies**,
   compare reading on active discussions with reading on quieter ones. Read the
   [metrics guide](docs/metrics.md) for definitions and troubleshooting.

### What readers see

The first personal recommendation leads the list. Recent unseen discussions can
appear between matches. On busy sites an unseen personal match with no replies in
the last hour can earn the tenth slot when the rest of the list is active. When
personal supply is short, discussions in watched or tracked
categories and tags and popular topics from Hot can fill the list. Each has a truthful
reason. The report counts each kind separately.

A first visit can show a preparation notice, a lack of history, no eligible matches or a
failure. A private MessageBus notification and up to 30 seconds of polling cover completion.
A populated list waits for the reader to request the new recommendations. An empty one
refreshes on readiness. Expired pagination offers a fresh list. The homepage registry on
compatible Discourse versions allows optional homepage placement. The plugin leaves the
site default alone.

## Operations and privacy

- Only public topics qualify. Recheck access to both the recommendation and its reasons,
  including ignores, mutes, tag permissions, exclusions and dismissals, on every page.
- A feed visit requests a shared sample of recent public discussion activity. While
  there is demand, Sidekiq can refresh it every two minutes. A missing, expired or
  sparse sample leaves the feed using prepared matches and last-post times. No
  extra setting, external service or per-reader job is required for this sample.
- Preparation runs in the background. A retained pool can serve immediately while a new
  one is prepared. Refresh normally starts after one hour. Empty pools and feedback can
  refresh after five minutes. A reader picking their first interest after an empty start
  gets one immediate preparation. A visit or dispatched warm-up enables reading collection
  for 24 hours. Membership in an allowed group alone does not start it.
- Postgres stores explicit choices, a bounded profile and candidate pool, and 90 days of
  daily totals. Temporary Redis buffers hold reading increments and short-lived list and
  attribution state. Private topic IDs can enter the temporary timing buffer. They are
  filtered before building the profile. No post text, per-view SQL log or cross-site
  tracking is added. See [storage and expiry](docs/architecture.md).
- Account deletion and anonymization clear reader-specific feed state even while the
  plugin is disabled. Site-level aggregate counts remain.
- The [ranking notes](docs/unified-ranking.md) cover research, scoring and its limits.
  The [pilot plan](docs/roadmap.md) and [cost probes](docs/performance.md) describe what
  still needs measurement on a real community.

## Upgrading

Ranking version 8 reuses the unified profile, feedback, prepared pool and daily
diagnostics. The activity update needs no additional migration. Deploy the web and
worker changes together and refresh any open lists from the previous ranking version.
The following migration instructions apply to sites upgrading from older prototypes.

The additive migration adds daily diagnostics and a separate checkpoint. Short-lived
snapshots use a separate key so older workers cannot interpret new attribution data as
legacy event flags. Deploy web and worker code together. Old single-method inventories
and pagination tokens are incompatible. The unified pool rebuilds in the background.
Existing feedback, inferred profiles and previously saved daily totals survive.
The dashboard starts measuring new outcomes at rollout, with no retroactive estimates.

**Run post-deployment migrations after old workers have drained.** The cleanup removes
the old default-method and choice-group settings, the per-user method preference and
the second pool. This step is irreversible. Back up first if rollback to a selectable
method is required. Old columns stay in place for compatibility. A migration from
earlier prototypes also retires the interest catalog and raw session and event ledgers.
The earlier per-user opt-out is no longer supported.

## Verify locally

Run from a Discourse checkout with a migrated test database.

```sh
plugin=plugins/discourse-personalized-feed
LOAD_PLUGINS=1 bin/rspec "$plugin/spec"
LOAD_PLUGINS=1 bin/qunit --standalone --target discourse-personalized-feed
(cd "$plugin" && pnpm lint)
TAKE_SCREENSHOTS=1 LOAD_PLUGINS=1 SCREENSHOTS_SUBSET=personalized-feed \
  bin/rspec spec/system/theme_screenshots_spec.rb
```

The [performance probes](docs/performance.md) use synthetic test data. The optional
[research replay](benchmarks/replay/README.md) runs independently of a live site.
