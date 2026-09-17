import { withPluginApi } from "discourse/lib/plugin-api";

const PLUGIN_ID = "discourse-personalized-feed";

export default {
  name: "personalized-feed-admin-navigation",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");
    if (!currentUser?.admin) {
      return;
    }

    withPluginApi((api) => {
      api.setAdminPluginIcon(PLUGIN_ID, "wand-magic-sparkles");
      api.addAdminPluginConfigurationNav(PLUGIN_ID, [
        {
          label: "personalized_feed.admin.title",
          route: "adminPlugins.show.personalized-feed",
          description: "personalized_feed.admin.description",
        },
      ]);
    });
  },
};
