import { service } from "@ember/service";
import DiscourseRoute from "discourse/routes/discourse";

export default class PersonalizedRoute extends DiscourseRoute {
  @service store;

  model() {
    return this.store.findFiltered("topicList", { filter: "personalized" });
  }
}
