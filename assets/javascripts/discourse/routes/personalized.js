import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

export default class PersonalizedRoute extends DiscourseRoute {
  model() {
    return ajax("/personalized-feed.json");
  }
}
