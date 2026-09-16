import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

export default class PersonalizedRoute extends DiscourseRoute {
  @service store;

  async afterModel(model) {
    // A failed status request must not hide an otherwise usable feed.
    const preferences = await ajax("/personalized-feed/preferences.json").catch(
      () => null
    );
    model.set("personalizedFeedPreferences", preferences);
  }

  model() {
    return this.store.findFiltered("topicList", { filter: "personalized" });
  }
}
