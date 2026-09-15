import { click, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { cloneJSON } from "discourse/lib/object";
import DiscoveryFixtures from "discourse/tests/fixtures/discovery-fixtures";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

let feedback;
let disabled;
let issuedTopic;
acceptance("Personalized feed", function (needs) {
  needs.user({ can_use_personalized_feed: true });
  needs.settings({ personalized_feed_enabled: true });
  needs.hooks.beforeEach(() => {
    feedback = null;
    disabled = false;
  });
  needs.pretender((server, helper) => {
    server.get("/personalized.json", () => {
      const fixture = cloneJSON(DiscoveryFixtures["/latest.json"]);
      fixture.topic_list.topics = fixture.topic_list.topics.slice(0, 2);
      issuedTopic = fixture.topic_list.topics[0].id;
      for (const topic of fixture.topic_list.topics) {
        topic.personalized_reasons = [{ kind: "semantic" }];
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
    server.post("/personalized-feed/events", () => [204, {}, ""]);
    server.put("/personalized-feed/feedback/:topicId", (request) => {
      feedback = {
        topicId: request.params.topicId,
        mode: new URLSearchParams(request.requestBody).get("mode"),
      };
      return helper.response({ success: "OK" });
    });
    server.get("/personalized-feed/preferences.json", () =>
      helper.response({
        personalization_disabled: disabled,
        embeddings_available: true,
        seeds: [
          {
            id: issuedTopic,
            title: "A discussion I read",
            excluded: feedback?.mode === "exclude_seed",
          },
        ],
      })
    );
    server.put("/personalized-feed/opt-out", (request) => {
      disabled =
        new URLSearchParams(request.requestBody).get("disabled") === "true";
      return helper.response({ success: "OK" });
    });
  });

  test("renders a native list with honest semantic explanations", async function (assert) {
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert
      .dom(".personalized-feed-reasons")
      .includesText("Related to discussions you engaged with");
    assert.dom(".personalized-feed-reasons").doesNotIncludeText("% match");
  });

  test("dismisses and restores a topic", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-dismiss");
    assert.strictEqual(feedback.mode, "dismiss");
    assert.dom(".topic-list .topic-list-item").exists({ count: 1 });
    await click(".personalized-feed-undo button");
    assert.strictEqual(feedback.mode, "undo");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
  });

  test("lets a user exclude evidence and turn personalization off", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");
    assert
      .dom(".personalized-feed-preferences")
      .includesText("A discussion I read");
    await click(".personalized-feed-preferences li button");
    assert.strictEqual(feedback.mode, "exclude_seed");
    await click(".personalized-feed-preferences input[type='checkbox']");
    assert.true(disabled);
    assert
      .dom(".personalized-feed-preferences")
      .includesText("Core Discourse reading history is unchanged");
  });
  test("does not keep feed tracking or controls on Latest", async function (assert) {
    await visit("/personalized");
    assert.dom(".personalized-feed-reasons").exists();
    await visit("/latest");
    assert.dom(".personalized-feed-reasons").doesNotExist();
  });
});
