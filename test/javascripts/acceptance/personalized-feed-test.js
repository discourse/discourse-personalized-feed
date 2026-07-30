import { click, findAll, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { cloneJSON } from "discourse/lib/object";
import DiscoveryFixtures from "discourse/tests/fixtures/discovery-fixtures";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

let submittedMode;
let submittedOptOut;

acceptance("Personalized feed", function (needs) {
  needs.user({ can_use_personalized_feed: true });
  needs.settings({ personalized_feed_enabled: true });

  needs.hooks.beforeEach(() => {
    submittedMode = null;
    submittedOptOut = null;
  });

  needs.pretender((server, helper) => {
    server.get("/personalized.json", () => {
      const fixture = cloneJSON(DiscoveryFixtures["/latest.json"]);
      fixture.topic_list.topics = fixture.topic_list.topics.slice(0, 2);
      fixture.topic_list.topics[0].personalized_reasons = [
        {
          kind: "interest",
          interest_id: 1,
          interest_name: "iPhone",
          contribution: 0.72,
        },
        { kind: "editorial", interest_name: "Staff picks", contribution: 0.5 },
      ];
      fixture.topic_list.topics[1].personalized_reasons = [
        { kind: "hot", contribution: 0.4 },
      ];
      return helper.response(fixture);
    });

    server.get("/personalized-feed/interests.json", () => {
      return helper.response({
        interests: [
          {
            id: 1,
            name: "iPhone",
            slug: "iphone",
            kind: "semantic",
            inferred_weight: 65,
            effective_weight: 65,
            preference: "automatic",
          },
        ],
        personalization_disabled: false,
      });
    });

    server.put("/personalized-feed/interests/1.json", (request) => {
      submittedMode = new URLSearchParams(request.requestBody).get("mode");
      return helper.response({ success: "OK", mode: submittedMode });
    });

    server.put("/personalized-feed/opt-out.json", (request) => {
      submittedOptOut = new URLSearchParams(request.requestBody).get(
        "disabled"
      );
      return helper.response({ success: "OK", disabled: submittedOptOut });
    });
  });

  test("renders the standard topic list with recommendation reasons", async function (assert) {
    await visit("/personalized");

    assert
      .dom(".topic-list .topic-list-item")
      .exists({ count: 2 }, "renders recommendations as topic list rows");
    assert
      .dom(".topic-list-item:nth-child(1) .personalized-feed-reasons")
      .includesText(
        "Because you're interested in iPhone",
        "explains the interest contribution"
      )
      .includesText(
        "Featured by Staff picks",
        "identifies editorial promotion separately"
      );
    assert
      .dom(".topic-list-item:nth-child(2) .personalized-feed-reasons")
      .includesText(
        "Popular in the community",
        "explains the Hot contribution"
      );
  });

  test("adjusts interest preferences from the tune modal", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");

    assert
      .dom(".personalized-feed-interests-modal [data-interest='iphone']")
      .includesText("65% match", "renders the effective interest weight");
    assert
      .dom("[data-interest='iphone'] button.is-selected")
      .hasText("Automatic", "identifies the active preference");

    const hideButton = findAll("[data-interest='iphone'] button").find(
      (button) => button.textContent.trim() === "Hide"
    );
    await click(hideButton);

    assert.strictEqual(submittedMode, "muted", "submits the selected override");
  });

  test("turns personalization off from the tune modal", async function (assert) {
    await visit("/personalized");
    await click(".personalized-feed-tune");

    await click(".personalized-feed-interests-modal__opt-out input");

    assert.strictEqual(
      submittedOptOut,
      "true",
      "submits the opt-out preference"
    );
    assert
      .dom(".personalized-feed-interests-modal [data-interest='iphone']")
      .doesNotExist("hides interest controls while personalization is off");
    assert
      .dom(".personalized-feed-interests-modal__opt-out-description")
      .exists("explains what the feed shows instead");
  });
});
