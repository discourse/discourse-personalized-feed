import { click, findAll, render } from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import PersonalizedFeed from "discourse/plugins/discourse-personalized-feed/discourse/components/personalized-feed";

const initialFeed = {
  feed_items: [
    {
      score: 0.82,
      topic: {
        id: 42,
        slug: "a-better-iphone-camera",
        title: "A better iPhone camera",
        views: 125,
        reply_count: 7,
        like_count: 12,
      },
      reasons: [
        {
          kind: "interest",
          interest_id: 1,
          interest_name: "iPhone",
          contribution: 0.72,
        },
        {
          kind: "editorial",
          interest_name: "Staff picks",
          contribution: 0.5,
        },
        { kind: "hot", contribution: 0.4 },
      ],
    },
  ],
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
};

const refreshedFeed = {
  ...initialFeed,
  interests: [
    {
      ...initialFeed.interests[0],
      effective_weight: 0,
      preference: "muted",
    },
  ],
};

function preferenceButton(label) {
  return findAll("[data-interest='iphone'] button").find(
    (button) => button.textContent.trim() === label
  );
}

module("Integration | Component | PersonalizedFeed", function (hooks) {
  setupRenderingTest(hooks);

  test("renders recommendations with transparent reasons and interest controls", async function (assert) {
    this.data = initialFeed;

    await render(<template><PersonalizedFeed @data={{this.data}} /></template>);

    assert
      .dom(".personalized-feed-card")
      .exists({ count: 1 }, "renders each recommended topic as a card");
    assert
      .dom(".personalized-feed-card__link")
      .hasText("A better iPhone camera", "renders the topic title")
      .hasAttribute(
        "href",
        "/t/a-better-iphone-camera/42",
        "links to the recommended topic"
      );
    assert
      .dom(".personalized-feed-card__reason")
      .exists({ count: 3 }, "renders every recommendation reason");
    assert
      .dom(".personalized-feed-card__reasons")
      .includesText(
        "Because you're interested in iPhone",
        "explains the interest contribution"
      )
      .includesText("Popular in the community", "explains the Hot contribution")
      .includesText(
        "Featured by Staff picks",
        "identifies editorial promotion separately"
      );
    assert
      .dom("[data-interest='iphone']")
      .includesText("65% match", "renders the effective interest weight");
    assert
      .dom("[data-interest='iphone'] button.is-selected")
      .hasText("Automatic", "identifies the active preference")
      .hasAttribute("aria-pressed", "true", "exposes the selected state");
  });

  test("refreshes rendered preference state after saving an override", async function (assert) {
    let submittedMode;
    let feedRequestCount = 0;

    pretender.put("/personalized-feed/interests/1.json", (request) => {
      submittedMode = new URLSearchParams(request.requestBody).get("mode");
      return response({ success: "OK", mode: submittedMode });
    });
    pretender.get("/personalized-feed.json", () => {
      feedRequestCount += 1;
      return response(refreshedFeed);
    });

    this.data = initialFeed;
    await render(<template><PersonalizedFeed @data={{this.data}} /></template>);

    await click(preferenceButton("Hide"));

    assert.strictEqual(submittedMode, "muted", "submits the selected override");
    assert.strictEqual(
      feedRequestCount,
      1,
      "reloads the feed after the override is saved"
    );
    assert
      .dom("[data-interest='iphone']")
      .includesText("0% match", "renders the refreshed effective weight");
    assert
      .dom("[data-interest='iphone'] button.is-selected")
      .hasText("Hide", "renders the refreshed preference as selected")
      .hasAttribute(
        "aria-pressed",
        "true",
        "exposes the refreshed selected state"
      );
  });

  test("keeps the current feed visible and reports a failed preference save", async function (assert) {
    pretender.put("/personalized-feed/interests/1.json", () => {
      return response(422, { success: false });
    });

    this.data = initialFeed;
    await render(<template><PersonalizedFeed @data={{this.data}} /></template>);

    await click(preferenceButton("More"));

    assert
      .dom("[data-test-personalized-feed-error]")
      .hasText(
        "Your preference could not be saved. Please try again.",
        "reports the failed save"
      );
    assert
      .dom(".personalized-feed-card")
      .exists("keeps the existing recommendation visible");
    assert
      .dom("[data-interest='iphone'] button.is-selected")
      .hasText("Automatic", "does not change the selected preference");
  });

  test("renders the warming-up state when there are no recommendations", async function (assert) {
    this.data = { feed_items: [], interests: initialFeed.interests };

    await render(<template><PersonalizedFeed @data={{this.data}} /></template>);

    assert
      .dom("[data-test-personalized-feed-empty]")
      .includesText("Your feed is warming up", "renders the empty-state title")
      .includesText(
        "Recent popular topics will appear after Hot scores and interest candidates have been refreshed.",
        "explains when recommendations will appear"
      );
  });
});
