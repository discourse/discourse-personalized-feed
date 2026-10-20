import {
  click,
  currentURL,
  settled,
  triggerKeyEvent,
  visit,
} from "@ember/test-helpers";
import { test } from "qunit";
import sinon from "sinon";
import { cloneJSON } from "discourse/lib/object";
import DiscoveryFixtures from "discourse/tests/fixtures/discovery-fixtures";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

let feedback;
let disabled;
let issuedTopic;
let embeddingsAvailable;
let preferencesRequests;
let events;
let reasonKind;
let failPreferences;
let failFeedback;
let showNewBadge;

function setupFeed(needs) {
  needs.user({ can_use_personalized_feed: true });
  needs.settings({ personalized_feed_enabled: true });
  needs.hooks.beforeEach(() => {
    feedback = null;
    disabled = false;
    embeddingsAvailable = true;
    preferencesRequests = 0;
    events = [];
    reasonKind = "semantic";
    failPreferences = false;
    failFeedback = false;
    showNewBadge = false;
  });
  needs.pretender((server, helper) => {
    server.get("/personalized.json", () => {
      const fixture = cloneJSON(DiscoveryFixtures["/latest.json"]);
      fixture.topic_list.topics = fixture.topic_list.topics.slice(0, 2);
      issuedTopic = fixture.topic_list.topics[0].id;
      if (showNewBadge) {
        fixture.topic_list.topics[0].unseen = true;
      }
      for (const topic of fixture.topic_list.topics) {
        topic.personalized_reasons = [{ kind: reasonKind }];
        topic.personalized_snapshot = "a".repeat(32);
      }
      if (feedback?.mode === "dismiss") {
        fixture.topic_list.topics = fixture.topic_list.topics.filter(
          (topic) => topic.id !== Number(feedback.topicId)
        );
      }
      fixture.topic_list.more_topics_url = null;
      return helper.response(fixture);
    });
    server.post("/personalized-feed/events", (request) => {
      events.push(...JSON.parse(request.requestBody).events);
      return [204, {}, ""];
    });
    server.put("/personalized-feed/feedback/:topicId", (request) => {
      if (failFeedback) {
        return helper.response(500, { errors: ["Unable to save feedback"] });
      }
      feedback = {
        topicId: request.params.topicId,
        mode: new URLSearchParams(request.requestBody).get("mode"),
      };
      return helper.response({ success: "OK" });
    });
    server.get("/personalized-feed/preferences.json", () => {
      preferencesRequests++;
      if (failPreferences) {
        return helper.response(500, { errors: ["Status unavailable"] });
      }
      return helper.response({
        personalization_disabled: disabled,
        embeddings_available: embeddingsAvailable,
        seeds: [
          {
            id: issuedTopic,
            title: "A discussion I read",
            excluded: feedback?.mode === "exclude_seed",
          },
        ],
      });
    });
    server.put("/personalized-feed/opt-out", (request) => {
      disabled =
        new URLSearchParams(request.requestBody).get("disabled") === "true";
      return helper.response({ success: "OK" });
    });
  });
}

acceptance("Personalized feed", function (needs) {
  setupFeed(needs);

  test("keeps reasons and feedback outside the topic heading", async function (assert) {
    showNewBadge = true;
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-options").exists({ count: 2 });
    assert
      .dom(".personalized-feed-options")
      .hasAttribute(
        "aria-label",
        `Feed options for ${DiscoveryFixtures["/latest.json"].topic_list.topics[0].title}`
      );
    assert.dom(".link-top-line .raw-topic-link").exists();
    assert.dom(".link-top-line .new-topic").exists();
    assert.dom(".link-top-line .personalized-feed-options").doesNotExist();
    assert.dom(".personalized-feed-reasons .raw-topic-link").doesNotExist();
    assert
      .dom(".personalized-feed-options")
      .hasAttribute("aria-expanded", "false");
    assert.dom(".personalized-feed-reasons").hasText("");
    assert.dom(".personalized-feed-more").doesNotExist();
    assert.dom(".personalized-feed-less").doesNotExist();
    assert.dom(".personalized-feed-dismiss").doesNotExist();
    await click(".personalized-feed-options");
    assert.dom(".personalized-feed-menu").includesText("Why this topic?");
    assert
      .dom(".personalized-feed-menu")
      .includesText(
        "related to discussions you have read, liked, or replied to"
      );
    assert.dom(".personalized-feed-more").hasText("More like this");
    assert.dom(".personalized-feed-less").hasText("Less like this");
    assert.dom(".personalized-feed-more .d-icon-thumbs-up").exists();
    assert.dom(".personalized-feed-less .d-icon-thumbs-down").exists();
    assert.dom(".personalized-feed-dismiss .d-icon-eye-slash").exists();
    assert.dom(".personalized-feed-menu .dropdown-menu__divider").exists();
    assert.dom(".personalized-feed-dismiss").hasText("Hide this topic");
    assert.dom(".personalized-feed-menu").doesNotIncludeText("% match");
    await triggerKeyEvent(document.activeElement, "keydown", "Escape");
    assert.dom(".personalized-feed-menu").doesNotExist();
    assert.dom(".personalized-feed-options").isFocused();
    assert.strictEqual(currentURL(), "/personalized");
    assert.strictEqual(feedback, null);
  });

  ["more", "less"].forEach((mode) => {
    test(`saves ${mode} feedback without opening the topic`, async function (assert) {
      await visit("/personalized");
      await click(".personalized-feed-options");
      await click(`.personalized-feed-${mode}`);
      assert.strictEqual(feedback.mode, mode);
      assert.strictEqual(Number(feedback.topicId), issuedTopic);
      assert.dom(".personalized-feed-menu").doesNotExist();
      assert.strictEqual(currentURL(), "/personalized");
      this.container.lookup("service:personalized-feed-tracker").flush();
      await settled();
      assert.false(events.some((event) => event.kind === "opened"));
    });
  });

  ["hot", "fresh"].forEach((kind) => {
    test(`explains ${kind} recommendations only in the menu`, async function (assert) {
      reasonKind = kind;
      await visit("/personalized");
      assert.dom(".personalized-feed-reasons").hasText("");
      await click(".personalized-feed-options");
      assert
        .dom(".personalized-feed-menu__reason")
        .includesText(
          kind === "hot"
            ? "community’s popular discussions"
            : "recently active discussions"
        );
      assert
        .dom(".personalized-feed-menu__reason")
        .includesText("not necessarily because of your activity");
    });
  });

  test("shows one fallback notice for multiple topics from backend status", async function (assert) {
    embeddingsAvailable = false;
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-status").exists({ count: 1 });
    assert
      .dom(".personalized-feed-status")
      .includesText("Topic embeddings are unavailable");
    assert.strictEqual(preferencesRequests, 1);
    await click(".personalized-feed-options");
    assert.strictEqual(
      preferencesRequests,
      1,
      "opening a row menu makes no status request"
    );
  });

  test("does not infer unavailable embeddings from hot rows", async function (assert) {
    reasonKind = "hot";
    await visit("/personalized");
    assert.dom(".personalized-feed-status").doesNotExist();
  });

  test("distinguishes opting out from unavailable embeddings", async function (assert) {
    disabled = true;
    embeddingsAvailable = false;
    await visit("/personalized");
    assert
      .dom(".personalized-feed-status")
      .hasText(
        "Personalization is off. Your feed uses popular and recently active discussions."
      );
    assert.dom(".personalized-feed-status").doesNotIncludeText("unavailable");
  });

  test("keeps the feed usable when status cannot be loaded", async function (assert) {
    failPreferences = true;
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-status").doesNotExist();
  });

  test("disables feedback actions while saving", async function (assert) {
    await visit("/personalized");
    const tracker = this.container.lookup("service:personalized-feed-tracker");
    let resolveFeedback;
    const pending = new Promise((resolve) => {
      resolveFeedback = resolve;
    });
    const stub = sinon.stub(tracker, "feedback").returns(pending);
    try {
      await click(".personalized-feed-options");
      await click(".personalized-feed-more");
      assert.dom(".personalized-feed-more").isDisabled();
      assert.dom(".personalized-feed-less").isDisabled();
      assert.dom(".personalized-feed-dismiss").isDisabled();
      assert.true(stub.calledOnce);
      resolveFeedback();
      await settled();
      assert.dom(".personalized-feed-menu").doesNotExist();
    } finally {
      resolveFeedback();
      stub.restore();
    }
  });

  test("allows retrying feedback after a save error", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-options");
    failFeedback = true;
    await click(".personalized-feed-more");
    assert.strictEqual(feedback, null);
    assert.dom(".dialog-body").includesText("Unable to save feedback");
    await click(".dialog-footer .btn-primary");
    assert.dom(".personalized-feed-more").isNotDisabled();
    failFeedback = false;
    await click(".personalized-feed-more");
    assert.strictEqual(feedback.mode, "more");
    assert.dom(".personalized-feed-menu").doesNotExist();
  });

  test("dismisses and restores a topic", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-options");
    await click(".personalized-feed-dismiss");
    assert.strictEqual(feedback.mode, "dismiss");
    assert.dom(".personalized-feed-menu").doesNotExist();
    assert.dom(".topic-list .topic-list-item").exists({ count: 1 });
    await click(".personalized-feed-undo button");
    assert.strictEqual(feedback.mode, "undo");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
  });

  test("lets a user exclude and restore evidence and toggle personalization", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");
    const toggle = ".personalized-feed-preferences [role='switch']";
    const seed = ".personalized-feed-preferences__seed";
    const seedAction = ".personalized-feed-preferences__seed-action";

    assert.dom(toggle).hasAttribute("aria-checked", "true");
    assert.dom(seed).includesText("A discussion I read");
    assert
      .dom(seedAction)
      .hasAttribute(
        "aria-label",
        "Exclude A discussion I read from personalization"
      );
    await click(seedAction);
    assert.strictEqual(feedback.mode, "exclude_seed");
    assert.dom(seed).includesText("Excluded from personalization");
    assert.dom(seedAction).hasText("Restore");

    await click(seedAction);
    assert.strictEqual(feedback.mode, "restore_seed");
    assert.dom(".personalized-feed-preferences__seed-status").doesNotExist();
    assert.dom(seedAction).hasText("Exclude");

    await click(toggle);
    assert.true(disabled);
    assert.dom(toggle).hasAttribute("aria-checked", "false");
    assert.dom(seed).doesNotExist();
    assert
      .dom(".personalized-feed-preferences")
      .includesText("Your Discourse reading history is unchanged");

    await click(toggle);
    assert.false(disabled);
    assert.dom(toggle).hasAttribute("aria-checked", "true");
    assert.dom(seed).exists();

    await click(".personalized-feed-preferences__done");
    assert.dom(".personalized-feed-preferences").doesNotExist();
  });

  test("keeps evidence unchanged after a failed save and allows retrying", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");
    failFeedback = true;

    await click(".personalized-feed-preferences__seed-action");
    assert.dom(".personalized-feed-preferences .alert-error").exists();
    assert
      .dom(".personalized-feed-preferences__seed-action")
      .hasText("Exclude");
    assert.dom(".personalized-feed-preferences__seed-action").isEnabled();

    failFeedback = false;
    await click(".personalized-feed-preferences__seed-action");
    assert.dom(".personalized-feed-preferences .alert-error").doesNotExist();
    assert
      .dom(".personalized-feed-preferences__seed-action")
      .hasText("Restore");
  });
  test("does not keep feed tracking or controls on Latest", async function (assert) {
    await visit("/personalized");
    assert.dom(".personalized-feed-reasons").exists();
    await visit("/latest");
    assert.dom(".personalized-feed-reasons").doesNotExist();
  });
});

acceptance("Personalized feed - mobile menu", function (needs) {
  needs.mobileView();
  setupFeed(needs);

  test("keeps the topic title and new badge together and opens a mobile options modal", async function (assert) {
    showNewBadge = true;
    await visit("/personalized");

    assert
      .dom(".topic-item-metadata .personalized-feed-options")
      .exists({ count: 2 });
    assert.dom(".topic-item-metadata > .main-link .raw-topic-link").exists();
    assert.dom(".topic-item-metadata > .main-link .new-topic").exists();
    assert
      .dom(".topic-item-metadata > .main-link .personalized-feed-options")
      .doesNotExist();
    assert
      .dom(".personalized-feed-options")
      .hasAttribute(
        "aria-label",
        `Feed options for ${DiscoveryFixtures["/latest.json"].topic_list.topics[0].title}`
      );
    await click(".personalized-feed-options");

    assert
      .dom('.fk-d-menu-modal[data-identifier="personalized-feed-options"]')
      .exists();
    assert.dom(".personalized-feed-menu").includesText("Why this topic?");
    assert.dom(".personalized-feed-more").hasText("More like this");
    assert.dom(".personalized-feed-less").hasText("Less like this");
    assert.dom(".personalized-feed-dismiss").hasText("Hide this topic");
    await triggerKeyEvent(document.activeElement, "keydown", "Escape");

    assert.dom(".personalized-feed-menu").doesNotExist();
    assert.dom(".personalized-feed-options").isFocused();
    assert.strictEqual(currentURL(), "/personalized");
    assert.strictEqual(feedback, null);
  });
});
