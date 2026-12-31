import {
  click,
  currentURL,
  fillIn,
  settled,
  triggerEvent,
  triggerKeyEvent,
  visit,
} from "@ember/test-helpers";
import { test } from "qunit";
import sinon from "sinon";
import { cloneJSON } from "discourse/lib/object";
import { applyBehaviorTransformer } from "discourse/lib/transformer";
import DiscourseURL from "discourse/lib/url";
import DiscoveryFixtures from "discourse/tests/fixtures/discovery-fixtures";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

let feedback;
let issuedTopic;
let statusRequests;
let events;
let reasonKind;
let failPreferences;
let failFeedback;
let choices;
let seedTitle;
let inlineStatus;
let showNewBadge;
let preparationStatus;
let preparationStatuses;
let emptyFeed;
let revealReadyTopics;
let feedRequests;
let prepareRequests;
let failPrepare;

function setupFeed(needs) {
  needs.user({ can_use_personalized_feed: true });
  needs.settings({ personalized_feed_enabled: true });
  needs.hooks.beforeEach(() => {
    feedback = null;
    statusRequests = 0;
    events = [];
    reasonKind = "semantic";
    seedTitle = "A discussion I read";
    choices = [];
    inlineStatus = true;
    failPreferences = false;
    failFeedback = false;
    showNewBadge = false;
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
        topic.personalized_reasons = [
          { kind: reasonKind, seed_title: seedTitle },
        ];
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
      if (inlineStatus) {
        preparationStatus = preparationStatuses.shift() || preparationStatus;
        fixture.topic_list.personalized_feed_status = {
          preparation_status: preparationStatus,
        };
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
      const choice = choices.find(
        (item) => item.id === Number(feedback.topicId)
      );
      if (feedback.mode === "exclude_seed") {
        choices.unshift({ id: issuedTopic, title: seedTitle, excluded: true });
      } else if (choice) {
        if (feedback.mode === "automatic") {
          choice.affinity = 0;
        } else if (feedback.mode === "undo") {
          choice.dismissed = false;
        } else if (feedback.mode === "restore_seed") {
          choice.excluded = false;
        }
        choices = choices.filter(
          (item) => item.excluded || item.dismissed || item.affinity
        );
      }
      return helper.response({ success: "OK" });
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
        preparation_status: preparationStatus,
      });
    });
    server.get("/personalized-feed/interests.json", (request) => {
      if (request.queryParams.q === "offline") {
        return helper.response(503, { errors: ["Search unavailable"] });
      }
      return helper.response({
        topics:
          request.queryParams.q === "guitar"
            ? [{ id: 7921, title: "First guitar" }]
            : [],
      });
    });
    server.get("/personalized-feed/preferences.json", (request) => {
      if (failPreferences) {
        return helper.response(500, { errors: ["Status unavailable"] });
      }
      const offset = Number(request.queryParams.offset) || 0;
      return helper.response({
        seeds:
          feedback?.mode === "exclude_seed"
            ? []
            : feedback?.topicId === "7921" && feedback.mode === "more"
              ? [{ id: 7921, title: "First guitar" }]
              : [{ id: issuedTopic, title: seedTitle }],
        choices: choices.slice(offset, offset + 1),
        per_page: 1,
        more_choices: choices.length > offset + 1,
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

  test("counts a middle click on activity once, ignoring a context menu", async function (assert) {
    await visit("/personalized");
    const activity = ".topic-list-item a.post-activity";
    await triggerEvent(activity, "auxclick", { button: 2 });
    assert.false(events.some((event) => event.kind === "opened"));
    await triggerEvent(activity, "auxclick", { button: 1 });
    await triggerEvent(activity, "auxclick", { button: 1 });
    assert.deepEqual(
      events.filter((event) => event.kind === "opened"),
      [{ kind: "opened", topic_id: issuedTopic, snapshot: "a".repeat(32) }]
    );
  });

  test("counts opening the focused row in a new tab from the keyboard", async function (assert) {
    await visit("/personalized");
    const open = sinon.stub(window, "open");
    await triggerKeyEvent(".topic-list-item", "keydown", "Enter", {
      metaKey: true,
    });
    assert.true(open.calledOnce);
    assert.strictEqual(
      events.find((event) => event.kind === "opened")?.topic_id,
      issuedTopic
    );
  });

  test("does not count a bulk selection as an open", async function (assert) {
    await visit("/personalized");
    const controller = this.container.lookup("controller:personalized");
    controller.bulkSelectHelper.bulkSelectEnabled = true;
    await settled();
    await click(".topic-list-item a.raw-topic-link");
    assert.strictEqual(currentURL(), "/personalized");
    assert.false(events.some((event) => event.kind === "opened"));
  });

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

  test("keeps the list intact when a page expires and offers a fresh ranking", async function (assert) {
    await visit("/personalized");
    const { model } = this.container.lookup("controller:personalized");
    await applyBehaviorTransformer(
      "discovery-topic-list-load-more",
      () => Promise.reject({ status: 404 }),
      { model }
    );
    await settled();
    assert
      .dom(".personalized-feed-page-error")
      .includesText("list has expired");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.strictEqual(feedRequests, 1);
    assert.false(model.loadingMore);
    assert.false(model.canLoadMore);

    await click(".personalized-feed-page-error button");
    assert.strictEqual(feedRequests, 2);
    assert.dom(".personalized-feed-page-error").doesNotExist();
  });

  test("shows tuning controls without refreshing an unchanged list", async function (assert) {
    await visit("/personalized");
    assert.dom(".personalized-feed-tune").hasText("Tune");
    assert.dom(".personalized-feed-method").doesNotExist();
    await click(".personalized-feed-tune");
    await click(".personalized-feed-preferences__done");
    assert.strictEqual(feedRequests, 1);
    assert.strictEqual(statusRequests, 0);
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
      .includesText("similar ground to “A discussion I read”");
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
      .includesText("discover something new");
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
        "Pick a topic you like",
        "the notice says how the feed becomes personal"
      );
    assert.dom(".personalized-feed-fallback__start").hasText("Choose a topic");
    assert.strictEqual(statusRequests, 0, "a settled status is not polled");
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
    reasonKind = "collaborative";
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.dom(".personalized-feed-preparation").doesNotExist();
    await click(".personalized-feed-options");
    assert
      .dom(".personalized-feed-menu__reason")
      .includesText(
        "People who liked posts in “A discussion I read” also liked posts here"
      );
    assert.strictEqual(statusRequests, 0);
    await triggerKeyEvent(document.activeElement, "keydown", "Escape");
    assert.dom(".personalized-feed-tune").exists();
  });

  ["tag", "category", "participants"].forEach((kind) => {
    test(`explains a ${kind} match and escapes the source discussion title`, async function (assert) {
      reasonKind = kind;
      seedTitle = "<em>About that recording</em>";
      await visit("/personalized");
      await click(".personalized-feed-options");
      assert.dom(".personalized-feed-menu__reason").includesText(seedTitle);
      assert.dom(".personalized-feed-menu__reason").includesText(kind);
      assert.dom(".personalized-feed-menu__reason em").doesNotExist();
    });
  });

  test("shows unavailable recommendations without a generic topic list", async function (assert) {
    preparationStatus = "unavailable";
    emptyFeed = true;
    await visit("/personalized");
    assert.dom(".topic-list").doesNotExist();
    assert
      .dom(".personalized-feed-preparation")
      .includesText("Recommendations are temporarily unavailable");
    assert
      .dom(".personalized-feed-preparation a")
      .hasAttribute("href", "/latest");
    assert.strictEqual(statusRequests, 0);
  });

  test("keeps an existing feed usable when status cannot be loaded", async function (assert) {
    inlineStatus = false;
    failPreferences = true;
    await visit("/personalized");
    assert.strictEqual(
      statusRequests,
      1,
      "legacy responses use the separate status endpoint"
    );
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
    assert.strictEqual(statusRequests, 2);
  });

  test("does not poll or refresh a populated feed while preparation runs", async function (assert) {
    preparationStatus = "pending";
    await visit("/personalized");
    assert.dom(".topic-list .topic-list-item").exists({ count: 2 });
    assert.strictEqual(statusRequests, 0);
    assert.strictEqual(feedRequests, 1);
  });

  test("lets the reader start from a public topic without opening it", async function (assert) {
    emptyFeed = true;
    preparationStatus = "no_history";
    await visit("/personalized");
    await click(".personalized-feed-preparation .empty-state__cta .btn");
    const field = ".personalized-feed-interests input";
    const search = ".personalized-feed-interests__submit";
    await fillIn(field, "offline");
    await click(search);
    assert
      .dom(".personalized-feed-interests__message")
      .includesText("try again");
    await fillIn(field, "another");
    await click(search);
    assert
      .dom(".personalized-feed-interests__message")
      .includesText("No new interests");
    await fillIn(field, "guitar");
    await click(search);
    assert
      .dom(".personalized-feed-interests__match")
      .includesText("First guitar");
    assert.strictEqual(feedback, null);

    await click(".personalized-feed-interests__add");
    assert.deepEqual(feedback, { topicId: "7921", mode: "more" });
    assert.dom(field).hasValue("");
    assert.dom(".personalized-feed-interests__match").doesNotExist();
    assert
      .dom(".personalized-feed-preferences__seed")
      .includesText("First guitar");
    assert.false(events.some((event) => event.kind === "opened"));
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
    assert.strictEqual(statusRequests, 15, "polling has a finite budget");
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
            ? "Choose one discussion you like"
            : "No recommendations right now"
        );
      assert.dom(".personalized-feed-preparation__retry").doesNotExist();
      assert.strictEqual(statusRequests, 0);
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
  test("recovers from a failed preferences request", async function (assert) {
    failPreferences = true;
    await visit("/personalized");
    await click(".personalized-feed-tune");
    assert.dom(".personalized-feed-preferences [role='alert']").exists();
    failPreferences = false;
    await click(".personalized-feed-preferences__retry");
    assert
      .dom(".personalized-feed-preferences__seed")
      .hasText("A discussion I read Exclude");
  });

  test("reviews older choices and can undo each action independently", async function (assert) {
    choices = [
      { id: 123, title: "Hidden and disliked", affinity: -1, dismissed: true },
      { id: 456, title: "A favorite", affinity: 1 },
    ];
    await visit("/personalized");
    await click(".personalized-feed-tune");
    await click('.personalized-feed-preferences__views input[value="choices"]');
    const list = ".personalized-feed-preferences__choices";
    assert.dom(list).includesText("Less like this");
    assert.dom(list).includesText("Hidden from your feed");
    assert.dom(list).doesNotIncludeText("A favorite");
    await click(".personalized-feed-preferences__older");
    assert.dom(list).includesText("A favorite");
    assert.dom(list).includesText("More like this");
    await click(".personalized-feed-preferences__newer");
    await click(`${list} [data-mode="automatic"]`);
    assert.deepEqual(feedback, { topicId: "123", mode: "automatic" });
    assert.dom(list).doesNotIncludeText("Less like this");
    assert.dom(list).includesText("Hidden from your feed");
    await click(`${list} [data-mode="undo"]`);
    assert.deepEqual(feedback, { topicId: "123", mode: "undo" });
    assert.dom(list).includesText("A favorite");
    await click(".personalized-feed-preferences__done");
    assert.strictEqual(feedRequests, 2, "refreshes only once after editing");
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

  test("credits a mobile tap on the row itself", async function (assert) {
    await visit("/personalized");
    const route = sinon.stub(DiscourseURL, "routeTo");
    await click(".topic-list-item .topic-item-stats");
    assert.true(route.calledOnce);
    assert.strictEqual(
      events.find((event) => event.kind === "opened")?.topic_id,
      issuedTopic
    );
  });

  test("tunes a feed on mobile", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");
    await click(".personalized-feed-preferences__seed-action");
    await click('.personalized-feed-preferences__views input[value="choices"]');
    assert
      .dom(".personalized-feed-preferences__choices")
      .includesText("Excluded from personalization");
    await click(
      '.personalized-feed-preferences__reset[data-mode="restore_seed"]'
    );
    assert.strictEqual(feedback.mode, "restore_seed");
    assert
      .dom(".personalized-feed-preferences__choices")
      .includesText("Your feedback will appear here");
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
