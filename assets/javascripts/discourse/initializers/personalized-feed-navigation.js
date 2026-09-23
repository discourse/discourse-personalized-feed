import { withPluginApi } from "discourse/lib/plugin-api";
import { i18n } from "discourse-i18n";

export default {
  name: "personalized-feed-navigation",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");

    if (!currentUser?.can_use_personalized_feed) {
      return;
    }

    withPluginApi((api) => {
      api.addNavigationBarItem({
        name: "personalized",
        displayName: i18n("personalized_feed.title"),
        title: i18n("personalized_feed.nav_title"),
        href: "/personalized",
        customFilter: (category, args) => !category && !args.tag,
      });

      api.addCommunitySectionLink({
        name: "personalized",
        route: "personalized",
        icon: "wand-magic-sparkles",
        text: i18n("personalized_feed.title"),
        title: i18n("personalized_feed.nav_title"),
      });
    });
  },
};
