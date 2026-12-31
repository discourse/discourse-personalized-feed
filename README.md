# Discourse personalized feed

**For you** is a native Discourse topic list at `/personalized`. A single ranking combines
a reader's interests with the pace of public replies, participation in related discussions,
shared likes, existing topic embeddings, visible tags and categories. It works without
Discourse AI. All signals stay on the same site. No training or embedding requests run
in the plugin.

**Experimental.** Keep Latest available while you evaluate For you on your site.

## Try it

1. Install the plugin and run the usual Discourse migrations. Enable
   `personalized_feed_enabled`. It is off by default.
2. Access starts with staff. Choose groups in `personalized_feed_allowed_groups`.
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
there are too few matches, the feed can add topics from watched or tracked
categories and tags, then popular topics from Hot. The report counts each source
separately. See [how ranking works](docs/architecture.md#ranking).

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

## Upgrading from selectable recommendation methods

Deploy web and worker code together. Existing feedback, inferred profiles and saved
daily totals survive. The plugin rebuilds prepared recommendations in the background.
Readers with an older list open should refresh it. New metrics start at rollout.

**Drain old workers before running post-deployment migrations.** The cleanup removes
the old method settings, per-user method preferences and alternate inventories.
Back up first if you need to roll back to selectable methods. This step is irreversible.

## Verify locally

Run from a Discourse checkout with a migrated test database.

```sh
plugin=plugins/discourse-personalized-feed
LOAD_PLUGINS=1 bin/rspec "$plugin/spec"
LOAD_PLUGINS=1 bin/qunit --standalone --target discourse-personalized-feed
(cd "$plugin" && pnpm lint)
```
