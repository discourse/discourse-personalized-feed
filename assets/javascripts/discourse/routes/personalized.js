import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

export default class PersonalizedRoute extends DiscourseRoute {
  @service store;
  @service topicTrackingState;

  async afterModel(model) {
    // A failed status request must not hide an otherwise usable feed.
    const preferences = await ajax("/personalized-feed/status.json").catch(
      () => null
    );
    model.set("personalizedFeedPreferences", preferences);
  }

  model() {
    return this.store.findFiltered("topicList", { filter: "personalized" });
  }

  setupController(controller) {
    super.setupController(...arguments);
    this.topicTrackingState.trackIncoming("personalized");
    controller.startPreparation();
  }

  deactivate() {
    super.deactivate(...arguments);
    this.controller.stopPreparation({ reset: true });
  }
}
