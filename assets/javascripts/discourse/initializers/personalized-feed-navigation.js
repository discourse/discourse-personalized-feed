import { withPluginApi } from "discourse/lib/plugin-api";
import { i18n } from "discourse-i18n";
import PersonalizedFeedReasons from "../components/personalized-feed-reasons";

export default {
  name: "personalized-feed-navigation",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");

    if (!currentUser?.can_use_personalized_feed) {
      return;
    }

    withPluginApi((api) => {
      // Custom list layouts may render a LatestTopicListItem in place of the topic cell.
      api.renderInOutlet("topic-list-before-link", PersonalizedFeedReasons);
      api.renderInOutlet(
        "above-latest-topic-list-item",
        PersonalizedFeedReasons
      );
      api.registerBehaviorTransformer(
        "discovery-topic-list-load-more",
        async ({ context: { model }, next }) => {
          if (model.filter !== "personalized") {
            return next();
          }
          try {
            return await next();
          } catch (error) {
            const status = error?.status ?? error?.jqXHR?.status;
            if (typeof status !== "number") {
              throw error;
            }
            // Stop infinite loading without replacing the reader's current
            // discussions with a differently ordered snapshot.
            model.setProperties({
              loadingMore: false,
              more_topics_url: null,
              personalizedFeedPageError:
                status === 404
                  ? "personalized_feed.page_expired"
                  : "personalized_feed.page_error",
            });
          }
        }
      );

      api.addNavigationBarItem({
        name: "personalized",
        displayName: i18n("personalized_feed.title"),
        title: i18n("personalized_feed.nav_title"),
        href: "/personalized",
        customFilter: (category, args) => !category && !args.tag,
      });
    });
  },
};
