import { click, currentURL, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { cloneJSON } from "discourse/lib/object";
import DiscoveryFixtures from "discourse/tests/fixtures/discovery-fixtures";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";
import { i18n } from "discourse-i18n";

for (const mobile of [false, true]) {
  acceptance(
    `Personalized feed navigation - ${mobile ? "mobile" : "desktop"}`,
    function (needs) {
      needs.user({ can_use_personalized_feed: true });
      needs.settings({
        personalized_feed_enabled: true,
        tagging_enabled: true,
        top_menu: "latest|top|categories",
      });
      needs.site({ top_menu_items: ["latest", "top", "categories"] });
      if (mobile) {
        needs.mobileView();
      }

      needs.pretender((server, helper) => {
        server.get("/personalized.json", () =>
          helper.response(cloneJSON(DiscoveryFixtures["/latest.json"]))
        );
        server.get("/personalized-feed/status.json", () =>
          helper.response({
            recommendation_method: "semantic",
            preparation_status: "ready",
            personalization_disabled: false,
          })
        );
        server.get("/personalized-feed/preferences.json", () =>
          helper.response({
            personalization_disabled: false,
            embeddings_available: true,
            seeds: [],
          })
        );
        server.post("/personalized-feed/events", () => [204, {}, ""]);
        server.get("/tag/12/notifications.json", () =>
          helper.response({
            tag_notification: {
              id: 12,
              name: "planters",
              notification_level: 1,
            },
          })
        );
        server.get("/tag/12/l/latest.json", () =>
          helper.response({
            users: [],
            primary_groups: [],
            topic_list: {
              can_create_topic: true,
              per_page: 30,
              tags: [
                {
                  id: 12,
                  name: "planters",
                  slug: "planters",
                  topic_count: 0,
                },
              ],
              topics: [],
            },
          })
        );
      });

      async function assertSelected(assert, mode, label) {
        if (mobile) {
          assert.dom(".list-control-toggle-link__text").hasText(label);
          await click(".list-control-toggle-link-trigger");
        }

        assert.dom(".nav-pills li.active").exists({ count: 1 });
        assert.dom(".nav-pills a.active").exists({ count: 1 });
        assert.dom('.nav-pills a[aria-current="page"]').exists({ count: 1 });
        assert.dom(`.nav-item_${mode}`).hasClass("active");
        assert
          .dom(`.nav-item_${mode} > a`)
          .hasClass("active")
          .hasAttribute("aria-current", "page");
        if (mode !== "personalized") {
          assert.dom(".nav-item_personalized").doesNotHaveClass("active");
          assert
            .dom(".nav-item_personalized > a")
            .doesNotHaveClass("active")
            .hasNoAttribute("aria-current");
        }
      }

      test("selects only the current tab through Latest → For you → Latest", async function (assert) {
        await visit("/latest");
        await assertSelected(assert, "latest", i18n("filters.latest.title"));

        await click(".nav-item_personalized > a");
        assert.strictEqual(currentURL(), "/personalized");
        await assertSelected(assert, "personalized", "For you");

        await click(".nav-item_latest > a");
        assert.strictEqual(currentURL(), "/latest");
        await assertSelected(assert, "latest", i18n("filters.latest.title"));
      });

      test("selects direct visits and clears selection on other modes", async function (assert) {
        await visit("/personalized");
        await assertSelected(assert, "personalized", "For you");

        await click(".nav-item_top > a");
        await assertSelected(assert, "top", i18n("filters.top.title"));

        await click(".nav-item_personalized > a");
        await assertSelected(assert, "personalized", "For you");
      });

      test("shows the global tab outside category and tag lists", async function (assert) {
        const sidebarLink =
          '.sidebar-section-link[data-link-name="personalized"]';

        async function visitList(url) {
          await visit(url);
          if (mobile) {
            await click(".list-control-toggle-link-trigger");
          }
          assert.dom(".nav-item_latest").exists();
        }

        await visitList("/latest");
        assert
          .dom(".nav-item_personalized > a")
          .exists()
          .hasAttribute("href", "/personalized");

        await visitList("/c/bug/1");
        assert.dom(".nav-item_personalized").doesNotExist();
        if (!mobile) {
          assert.dom(sidebarLink).exists("sidebar link remains in categories");
        }

        await visitList("/tag/planters/12");
        assert.dom(".nav-item_personalized").doesNotExist();
        if (!mobile) {
          assert.dom(sidebarLink).exists("sidebar link remains in tags");
        }

        await visitList("/latest");
        assert
          .dom(".nav-item_personalized > a")
          .exists()
          .hasAttribute("href", "/personalized");
      });

      if (!mobile) {
        test("uses native route activation for the sidebar link", async function (assert) {
          const link = '.sidebar-section-link[data-link-name="personalized"]';
          await visit("/latest");
          assert.dom(link).doesNotHaveClass("active");
          await click(link);
          assert.strictEqual(currentURL(), "/personalized");
          assert.dom(link).hasClass("active");
          await click(".nav-item_latest > a");
          assert.dom(link).doesNotHaveClass("active");
          await visit("/personalized");
          assert.dom(link).hasClass("active");
        });
      }
    }
  );
}
