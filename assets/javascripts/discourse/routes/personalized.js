import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

export default class PersonalizedRoute extends DiscourseRoute {
  @service store;
  @service topicTrackingState;

  async afterModel(model) {
    // Older app servers may still omit the first-page status during a rollout.
    const status =
      model.topic_list?.personalized_feed_status ??
      (await ajax("/personalized-feed/status.json").catch(() => null));
    model.set("personalizedFeedStatus", status);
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
