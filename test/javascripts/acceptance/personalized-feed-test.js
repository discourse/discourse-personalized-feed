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
let issuedTopic;
let embeddingsAvailable;
let statusRequests;
let events;
let reasonKind;
let failPreferences;
let failFeedback;
let showNewBadge;
let recommendationMethod;
let preparationStatus;
let preparationStatuses;
let emptyFeed;
let revealReadyTopics;
let feedRequests;
let prepareRequests;
let failPrepare;
let canChooseMethod;

function setupFeed(needs) {
  needs.user({ can_use_personalized_feed: true });
  needs.settings({ personalized_feed_enabled: true });
  needs.hooks.beforeEach(() => {
    canChooseMethod = false;
    feedback = null;
    embeddingsAvailable = true;
    statusRequests = 0;
    events = [];
    reasonKind = "semantic";
    failPreferences = false;
    failFeedback = false;
    showNewBadge = false;
    recommendationMethod = "semantic";
    preparationStatus = "ready";
    preparationStatuses = [];
    emptyFeed = false;
    revealReadyTopics = false;
    feedRequests = 0;
    prepareRequests = 0;
    failPrepare = false;
  });
  needs.pretender((server, helper) => {
    server.get("/personalized.json", () => {
      feedRequests++;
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
      if (emptyFeed) {
        fixture.topic_list.topics = [];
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
    server.put("/personalized-feed/preferences.json", (request) => {
      recommendationMethod = new URLSearchParams(request.requestBody).get(
        "method"
      );
      reasonKind = recommendationMethod;
      return helper.response({ recommendation_method: recommendationMethod });
    });
    server.get("/personalized-feed/status.json", () => {
      statusRequests++;
      if (failPreferences) {
        return helper.response(500, { errors: ["Status unavailable"] });
      }
      preparationStatus = preparationStatuses.shift() || preparationStatus;
      if (preparationStatus === "ready" && revealReadyTopics) {
        emptyFeed = false;
      }
      return helper.response({
        can_choose_method: canChooseMethod,
        recommendation_method: recommendationMethod,
        preparation_status: preparationStatus,
      });
    });
    server.get("/personalized-feed/preferences.json", () => {
      if (failPreferences) {
        return helper.response(500, { errors: ["Status unavailable"] });
      }
      return helper.response({
        can_choose_method: canChooseMethod,
        recommendation_method: recommendationMethod,
        preparation_status: preparationStatus,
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
    server.post("/personalized-feed/prepare.json", () => {
      prepareRequests++;
      return failPrepare
        ? helper.response(500, { errors: ["Preparation unavailable"] })
        : helper.response(204, null);
    });
  });
}

acceptance("Personalized feed", function (needs) {
  setupFeed(needs);

  test("does not inherit incoming topics from Latest", async function (assert) {
    await visit("/latest");
    const tracking = this.container.lookup("service:topic-tracking-state");
    const notify = (topicId) =>
      tracking.notifyIncoming({
        message_type: "new_topic",
        topic_id: topicId,
        payload: { category_id: 1 },
      });

    notify(999001);
    await settled();
    assert.dom(".show-more").exists();

    await visit("/personalized");
    assert.dom(".show-more").doesNotExist();
    notify(999002);
    await settled();
    assert.dom(".show-more").doesNotExist();
    assert.strictEqual(tracking.incomingCount, 0);

    await visit("/latest");
    notify(999003);
    await settled();
    assert.dom(".show-more").exists();
  });

  test("testers switch methods at the top of the feed", async function (assert) {
    canChooseMethod = true;
    await visit("/personalized");
    assert
      .dom(".personalized-feed-method")
      .hasClass("d-segmented-control")
      .hasClass("d-segmented-control--small");
    assert.dom('.personalized-feed-method input[value="semantic"]').isChecked();
    await click('.personalized-feed-method input[value="collaborative"]');
    assert
      .dom('.personalized-feed-method input[value="collaborative"]')
      .isChecked();
    assert.dom(".topic-list").exists();
    assert.dom(".personalized-feed-tune").doesNotExist();
    await click('.personalized-feed-method input[value="semantic"]');
    assert.dom(".personalized-feed-tune").hasText("Tune");
    assert
      .dom(".personalized-feed-navigation .personalized-feed-controls")
      .exists();
    assert.dom(".personalized-feed-method__description").doesNotExist();
    await click(".personalized-feed-method-help__button");
    assert
      .dom(".fk-d-tooltip__content")
      .includesText("Like-based finds topics");
  });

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

  test("explains fresh exploration only in the menu", async function (assert) {
    reasonKind = "fresh";
    await visit("/personalized");
    assert.dom(".personalized-feed-reasons").hasText("");
    await click(".personalized-feed-options");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText("recently active discussions");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText("not necessarily because of your activity");
  });

  test("explains a popular feed to a reader without history", async function (assert) {
    reasonKind = "popular";
    preparationStatus = "no_history";
    await visit("/personalized");
    assert
      .dom(".topic-list .topic-list-item")
      .exists({ count: 2 }, "popular topics are listed");
    assert
      .dom(".personalized-feed-preparation")
      .doesNotExist("the empty state is not shown");
    assert
      .dom(".personalized-feed-fallback")
      .includesText(
        "Read, like, or reply to a few",
        "the notice says how the feed becomes personal"
      );
    assert
      .dom(".personalized-feed-fallback button")
      .doesNotExist("there is nothing to retry or show");
    assert.strictEqual(statusRequests, 1, "a settled status is not polled");
    await click(".personalized-feed-options");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText(
        "popular in this community",
        "the row explains why it was included"
      );
  });

  test("explains topics from followed categories and tags in the menu", async function (assert) {
    reasonKind = "followed";
    preparationStatus = "no_matches";
    await visit("/personalized");
    assert
      .dom(".personalized-feed-fallback")
      .includesText(
        "haven’t found discussions that match your interests yet",
        "the notice explains the missing recommendations"
      );
    await click(".personalized-feed-options");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText(
        "category or tag you are watching or tracking",
        "the row names the followed category or tag as the reason"
      );
  });

  test("offers ready recommendations instead of replacing a popular feed", async function (assert) {
    reasonKind = "popular";
    preparationStatuses = ["pending", "ready"];
    await visit("/personalized");
    assert
      .dom(".topic-list .topic-list-item")
      .exists({ count: 2 }, "popular topics are listed while preparing");
    assert
      .dom(".personalized-feed-fallback")
      .includesText(
        "Your recommendations are ready",
        "the notice announces the prepared recommendations"
      );
    assert.strictEqual(
      feedRequests,
      1,
      "the populated list is not replaced automatically"
    );

    reasonKind = "semantic";
    await click(".personalized-feed-fallback__show");
    assert.strictEqual(feedRequests, 2, "the reader asked for the new list");
    assert
      .dom(".personalized-feed-fallback")
      .doesNotExist("a personal feed has no fallback notice");
  });

  test("retries a failed preparation from a popular feed", async function (assert) {
    reasonKind = "popular";
    preparationStatus = "failed";
    await visit("/personalized");
    assert
      .dom(".personalized-feed-fallback")
      .includesText(
        "We couldn’t prepare your recommendations",
        "the notice reports the failure"
      );
    assert
      .dom(".topic-list .topic-list-item")
      .exists({ count: 2 }, "popular topics remain available");

    preparationStatus = "ready";
    await click(".personalized-feed-fallback__retry");
    assert.strictEqual(prepareRequests, 1, "preparation is requested again");
    assert
      .dom(".personalized-feed-fallback__show")
      .exists("the prepared recommendations are offered");
  });

  test("explains shared likes without requiring embeddings", async function (assert) {
    reasonKind = recommendationMethod = "collaborative";
    embeddingsAvailable = false;
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-preparation").doesNotExist();
    await click(".personalized-feed-options");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText("likes shared across discussions that interest you");
    assert.strictEqual(statusRequests, 1);
    await triggerKeyEvent(document.activeElement, "keydown", "Escape");
    assert.dom(".personalized-feed-tune").doesNotExist();
    assert.dom(".personalized-feed-preferences").doesNotExist();
  });

  test("shows unavailable recommendations without a generic topic list", async function (assert) {
    preparationStatus = "unavailable";
    embeddingsAvailable = false;
    emptyFeed = true;
    await visit("/personalized");
    assert.dom(".topic-list").doesNotExist();
    assert
      .dom(".personalized-feed-preparation")
      .includesText("Recommendations are temporarily unavailable");
    assert
      .dom(".personalized-feed-preparation a")
      .hasAttribute("href", "/latest");
    assert.strictEqual(statusRequests, 1);
  });

  test("keeps an existing feed usable when status cannot be loaded", async function (assert) {
    failPreferences = true;
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-preparation").doesNotExist();
  });

  test("refreshes an empty first visit once when preparation finishes", async function (assert) {
    emptyFeed = revealReadyTopics = true;
    preparationStatuses = ["pending", "pending", "ready"];
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-preparation").doesNotExist();
    assert.strictEqual(
      feedRequests,
      2,
      "only the initial empty list is replaced"
    );
    assert.strictEqual(statusRequests, 4);
  });

  test("does not poll or refresh a populated feed while preparation runs", async function (assert) {
    preparationStatus = "pending";
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.strictEqual(statusRequests, 1);
    assert.strictEqual(feedRequests, 1);
  });

  test("can prepare again after changing interests on the same visit", async function (assert) {
    emptyFeed = revealReadyTopics = true;
    preparationStatuses = ["pending", "ready"];
    await visit("/personalized");
    await click(".personalized-feed-options");

    emptyFeed = true;
    preparationStatuses = ["pending", "ready"];
    await click(".personalized-feed-more");

    assert.strictEqual(feedRequests, 4);
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-preparation").doesNotExist();
  });

  test("stops waiting and allows retrying preparation", async function (assert) {
    emptyFeed = true;
    preparationStatus = "pending";
    await visit("/personalized");
    assert
      .dom(".personalized-feed-preparation")
      .includesText("Your feed needs a little longer");
    assert
      .dom(".personalized-feed-preparation")
      .hasAttribute("aria-busy", "false");
    assert.strictEqual(statusRequests, 16, "polling has a finite budget");
    assert.strictEqual(feedRequests, 1);
    emptyFeed = false;
    preparationStatus = "ready";
    await click(".personalized-feed-preparation__retry");
    assert.strictEqual(prepareRequests, 1);
    assert.strictEqual(feedRequests, 2);
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
  });

  test("offers another retry after preparation fails", async function (assert) {
    emptyFeed = true;
    preparationStatus = "failed";
    failPrepare = true;
    await visit("/personalized");
    await click(".personalized-feed-preparation__retry");
    assert.strictEqual(prepareRequests, 1);
    assert.dom(".personalized-feed-preparation__retry").isNotDisabled();
    assert
      .dom(".personalized-feed-preparation")
      .includesText("We couldn’t prepare your feed");
  });

  ["no_history", "no_matches"].forEach((status) => {
    test(`provides an honest ${status} state without waiting`, async function (assert) {
      emptyFeed = true;
      preparationStatus = status;
      await visit("/personalized");
      assert.dom(".topic-list").doesNotExist();
      assert
        .dom(".personalized-feed-preparation")
        .includesText(
          status === "no_history"
            ? "Read, like, or reply to a few discussions"
            : "No recommendations right now"
        );
      assert.dom(".personalized-feed-preparation__retry").doesNotExist();
      assert.strictEqual(statusRequests, 1);
    });
  });

  test("does not repeatedly refresh an empty ready inventory", async function (assert) {
    emptyFeed = true;
    await visit("/personalized");
    assert.strictEqual(feedRequests, 2);
    assert
      .dom(".personalized-feed-preparation")
      .includesText("No recommendations right now");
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

  test("lets a user exclude and restore evidence", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");
    const toggle = ".personalized-feed-preferences [role='switch']";
    const seed = ".personalized-feed-preferences__seed";
    const seedAction = ".personalized-feed-preferences__seed-action";

    assert.dom(toggle).doesNotExist();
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

  test("testers can switch methods and open the explanation on mobile", async function (assert) {
    canChooseMethod = true;
    await visit("/personalized");
    assert
      .dom(".personalized-feed-method")
      .hasClass("d-segmented-control")
      .hasClass("d-segmented-control--small");
    await click('.personalized-feed-method input[value="collaborative"]');
    assert
      .dom('.personalized-feed-method input[value="collaborative"]')
      .isChecked();
    await click(".personalized-feed-method-help__button");
    assert
      .dom(".fk-d-tooltip__content")
      .includesText("Like-based finds topics");
    assert.dom(".personalized-feed-tune").doesNotExist();
  });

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
