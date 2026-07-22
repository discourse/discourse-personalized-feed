import { withPluginApi } from "discourse/lib/plugin-api";
import { i18n } from "discourse-i18n";

export default {
  name: "personalized-feed-navigation",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");
    const siteSettings = container.lookup("service:site-settings");

    if (!currentUser || !siteSettings.personalized_feed_enabled) {
      return;
    }

    withPluginApi((api) => {
      api.addNavigationBarItem({
        name: "personalized",
        displayName: i18n("personalized_feed.title"),
        title: i18n("personalized_feed.nav_title"),
        href: "/personalized",
      });

      api.addCommunitySectionLink({
        name: "personalized",
        href: "/personalized",
        icon: "wand-magic-sparkles",
        text: i18n("personalized_feed.title"),
        title: i18n("personalized_feed.nav_title"),
      });
    });
  },
};
