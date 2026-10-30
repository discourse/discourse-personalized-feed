import { visit } from "@ember/test-helpers";
import { test } from "qunit";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

let model;

acceptance("Personalized feed admin", function (needs) {
  needs.user({ admin: true });
  needs.pretender((server, helper) => {
    server.get("/admin/plugins/discourse-personalized-feed.json", () =>
      helper.response({
        id: "discourse-personalized-feed",
        name: "discourse-personalized-feed",
        enabled: true,
      })
    );
    server.get("/admin/personalized-feed.json", () => helper.response(model));
  });

  test("compares method counts with their own denominators", async function (assert) {
    model = {
      embeddings_available: true,
      eligible_personalized_visits: 11,
      measured_visits: 16,
      personalized_first_page_topics: 40,
      first_page_topics: 52,
      by_method: {
        semantic: {
          visits: 10,
          eligible_visits: 8,
          empty_visits: 2,
          first_page_topics: 40,
          personalized_topics: 30,
          exposed: 20,
          opened: 4,
          preparations: 9,
        },
        collaborative: {
          visits: 6,
          eligible_visits: 3,
          empty_visits: 3,
          first_page_topics: 12,
          personalized_topics: 10,
          exposed: 7,
          opened: 2,
          preparations: 5,
        },
      },
    };

    await visit("/admin/plugins/discourse-personalized-feed/personalized-feed");

    const semantic = '[data-recommendation-method="semantic"]';
    const collaborative = '[data-recommendation-method="collaborative"]';
    assert.dom(semantic).includesText("Topic similarity");
    assert.dom(semantic).includesText("8 / 10");
    assert.dom(semantic).includesText("30 / 40");
    assert.dom(semantic).includesText("4 / 20");
    assert.dom(collaborative).includesText("Shared likes");
    assert.dom(collaborative).includesText("3 / 6");
    assert.dom(collaborative).includesText("10 / 12");
    assert.dom(collaborative).includesText("2 / 7");
    assert
      .dom(".personalized-feed-admin")
      .includesText("does not establish which method performs better");
  });
});
